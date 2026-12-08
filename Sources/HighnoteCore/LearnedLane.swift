import Foundation

/// The learned melody a take draws ahead of the playhead, with the part of the take's own song time that plays.
public struct UpcomingLine: Sendable {
    /// The melody as it stood when the take began, so what the lane draws never changes under it while the learner works.
    public var melody: LearnedMelody
    /// The song times, in the take's own time, from where the take landed to where it stops. The lane shows no learned
    /// notes outside them, since nothing there plays.
    public var songRange: ClosedRange<Double>
    /// A learned note counts as sung where its salience peak is above this.
    public var threshold: Double

    public init(melody: LearnedMelody, songRange: ClosedRange<Double>, threshold: Double) {
        self.melody = melody
        self.songRange = songRange
        self.threshold = threshold
    }
}

/// What the lane draws while a take runs on a song with a learned melody: the learned notes ahead of the playhead, in
/// the heard frame, with the take's own line in the stretches the melody doesn't cover.
public enum LearnedLane {
    /// How many seconds the lane shows.
    public static let secondsVisible = 6.0
    /// Where the playhead sits, as a share of the lane's width.
    public static let playheadFraction = 0.85
    /// Where it sits in a take that draws learned notes, which leaves 3.6 s of the song ahead of it.
    public static let upcomingPlayheadFraction = 0.4

    public static func playheadFraction(drawsUpcoming: Bool) -> Double {
        drawsUpcoming ? upcomingPlayheadFraction : playheadFraction
    }

    /// The host times at the lane's left and right edges when the playhead is at `now`.
    public static func window(now: Double, drawsUpcoming: Bool) -> (from: Double, to: Double) {
        let fraction = playheadFraction(drawsUpcoming: drawsUpcoming)
        return (now - fraction * secondsVisible, now + (1 - fraction) * secondsVisible)
    }

    /// The target track for the host times `from` to `to`, sorted by time, in the heard frame. A learned note of stored
    /// song time `u` is at `clock.tapHost(song: u - alignment) + outputLatency`, since the stored song's time is the
    /// take's plus `alignment`. `live` is the take's own line, already shifted by `outputLatency`. A live reading is
    /// left out when its place in the stored song is inside a learned stretch, so each moment has one line, and the two
    /// meet where a learned stretch ends.
    ///
    /// `runSong` is the part of the take's own song time that plays, so the lane never shows learned notes from before
    /// the take began or after it ends.
    ///
    /// The work is that of the window, however long the song is: the learned stretches are searched by bisection, and
    /// only the frames inside the window are read.
    public static func target(
        melody: LearnedMelody, clock: SongClock, alignment: Double, outputLatency: Double, live: [PitchPoint],
        from: Double, to: Double, runSong: ClosedRange<Double> = -Double.infinity...Double.infinity, threshold: Double
    ) -> [PitchPoint] {
        guard from.isFinite, to.isFinite, from < to, alignment.isFinite, outputLatency.isFinite, threshold.isFinite
        else { return live }

        let spans = melody.learned
        var shown: [PitchPoint] = []
        shown.reserveCapacity(live.count)
        for point in live {
            let stored = clock.song(tapHost: point.time - outputLatency) + alignment
            if !isLearned(stored, in: spans) { shown.append(point) }
        }

        let low = max(clock.song(tapHost: from - outputLatency) + alignment, runSong.lowerBound + alignment)
        let high = min(clock.song(tapHost: to - outputLatency) + alignment, runSong.upperBound + alignment)
        var learned: [PitchPoint] = []
        if low < high {
            learned.reserveCapacity(min((Numeric.int((high - low) / MelodyLine.frameSeconds, .up) ?? 0) + 1, 4_096))
            var index = firstSpan(endingAfter: low, in: spans)
            while index < spans.count, spans[index].start < high {
                let clipped = SongSpan(max(spans[index].start, low), min(spans[index].end, high))
                for k in melody.frameRange(of: clipped) {
                    let song = Double(k) * MelodyLine.frameSeconds
                    let midi = melody.frames[k].flatMap { $0.peak > threshold ? $0.midi : nil }
                    learned.append(PitchPoint(time: clock.tapHost(song: song - alignment) + outputLatency, midi: midi))
                }
                index += 1
            }
        }
        return merged(learned, shown)
    }

    /// Whether `song` is inside one of `spans`, which are sorted and disjoint.
    static func isLearned(_ song: Double, in spans: [SongSpan]) -> Bool {
        let index = firstSpan(endingAfter: song, in: spans)
        return index < spans.count && spans[index].start <= song
    }

    /// The index of the first span that ends after `value`, by bisection.
    private static func firstSpan(endingAfter value: Double, in spans: [SongSpan]) -> Int {
        var low = 0
        var high = spans.count
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].end > value { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private static func merged(_ a: [PitchPoint], _ b: [PitchPoint]) -> [PitchPoint] {
        var result: [PitchPoint] = []
        result.reserveCapacity(a.count + b.count)
        var i = 0
        var j = 0
        while i < a.count || j < b.count {
            if j == b.count || (i < a.count && a[i].time <= b[j].time) {
                result.append(a[i])
                i += 1
            } else {
                result.append(b[j])
                j += 1
            }
        }
        return result
    }
}

/// How a take's alignment with the learned melody is kept while it runs. The take starts on the song's clock, which is
/// typically exact and at worst about 50 ms off, and moves toward what its own line says in small steps, so what the
/// lane draws never jumps. The alignment has the sign `LineAligner` gives its lag: the stored song's time is the take's
/// plus the alignment.
public enum LiveAlignment {
    /// The most the alignment moves in one tick.
    public static let stepSeconds = 0.005
    /// Two estimates this close agree.
    public static let agreementSeconds = 0.004
    /// How much of the take's recent line an estimate is made from.
    public static let windowSeconds = 20.0
    /// The readings from the take's start that are left out, while the song and the tap settle.
    public static let skipSeconds = 1.5
    /// The newest readings left out, which the model hasn't had its right-hand context for.
    public static let recentSeconds = 0.2
    public static let minimumFrames = 300

    /// `current` moved toward `target` by at most `stepSeconds`, and left where it is without a usable target.
    public static func eased(_ current: Double, toward target: Double?) -> Double {
        guard let target, target.isFinite else { return current }
        return current + min(max(target - current, -stepSeconds), stepSeconds)
    }

    /// The song times, in the take's own song time, that an estimate is made from when the listener is `heard` seconds
    /// into the song and the take landed at `landed`.
    public static func estimateWindow(landed: Double, heard: Double) -> (from: Double, to: Double) {
        (max(landed + skipSeconds, heard - windowSeconds), heard - recentSeconds)
    }

    /// What an estimate sets as the target: the estimate itself when it agrees with the one before it, else nothing. A
    /// window that locks onto a wrong lag once is then never followed.
    public static func accepted(_ estimate: Double, previous: Double?) -> Double? {
        guard estimate.isFinite, let previous, abs(estimate - previous) <= agreementSeconds else { return nil }
        return estimate
    }
}
