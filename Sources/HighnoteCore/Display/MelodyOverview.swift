import Foundation

/// A learned melody's whole length, squeezed into columns of equal song time for the learning panel and the idle screen
/// to draw as one flowing line. Only what has been learned is in it.
public enum MelodyOverview {
    /// Learned voiced frames are summed into bins this many seconds wide, so a column reads a few dozen bins and
    /// not thousands of frames.
    public static let binSeconds = 0.5
    /// A column's pitch is the mean of the voiced learned frames around it, each weighted by a Gaussian of its bin's
    /// distance from the column's middle with this standard deviation, so the line follows a song's register, which
    /// verses and choruses move, and not its notes.
    public static let sigmaSeconds = 2.5
    /// The weight is cut off this many seconds from the column's middle.
    public static let reachSeconds = 6.0
    /// A column needs this many seconds of voiced learned frames in the bins within `neighborhoodSeconds` of its
    /// middle to have a pitch, so a long instrumental break is a gap, and a column that sits a few frames from a
    /// learned stretch says nothing.
    public static let minimumVoicedSeconds = 0.5
    public static let neighborhoodSeconds = 3.0
    /// Semitones past the 5th and 95th percentiles of the columns' pitches that the range starts with.
    public static let margin = 2.0
    /// Semitones past them when the range has to grow to hold what was learned later.
    public static let growMargin = 3.0
    public static let minimumSpan = 14.0
    static let lowPercentile = 0.05
    static let highPercentile = 0.95

    /// Each of `count` equal columns of the song's length holds the weighted mean pitch of the voiced learned frames
    /// around its middle, and is nil where its middle isn't in a learned stretch, even when frames near it are, and
    /// where the bins within `neighborhoodSeconds` of it hold under `minimumVoicedSeconds` of voiced frames. A frame
    /// outside the learned stretches is never read, whatever it holds.
    ///
    /// It reads the learned stretches' frames once into bins and then each column reads the bins within
    /// `reachSeconds` of it, so the work is the frames plus the columns, and it is for when the melody's `learned`
    /// changes, not for each time the overview is drawn. Neighboring columns share nearly all of their weight, so
    /// the line moves between them by a small part of the melody's own change of register.
    public static func columns(_ melody: LearnedMelody, count: Int, threshold: Double) -> [Double?] {
        guard count > 0, melody.duration.isFinite, melody.duration > 0 else { return [] }
        let learned = SongSpans.union(melody.learned)
        let binCount = Int((melody.duration / binSeconds).rounded(.up)) + 1
        var sums = [Double](repeating: 0, count: binCount)
        var counts = [Int](repeating: 0, count: binCount)
        for span in learned {
            for k in melody.frameRange(of: span) {
                guard let frame = melody.frames[k], frame.peak > threshold, frame.midi.isFinite else { continue }
                let bin = min(Int(Double(k) * MelodyLine.frameSeconds / binSeconds), binCount - 1)
                sums[bin] += frame.midi
                counts[bin] += 1
            }
        }
        let needed = Int((minimumVoicedSeconds / MelodyLine.frameSeconds).rounded(.up))
        let seconds = melody.duration / Double(count)
        return (0..<count).map { column in
            let middle = (Double(column) + 0.5) * seconds
            guard learned.contains(where: { $0.start <= middle && middle < $0.end }) else { return nil }
            let first = max(0, Int(((middle - reachSeconds) / binSeconds).rounded(.down)))
            let last = min(binCount - 1, Int(((middle + reachSeconds) / binSeconds).rounded(.down)))
            var near = 0
            var weighted = 0.0
            var weights = 0.0
            for bin in first...last {
                let distance = abs((Double(bin) + 0.5) * binSeconds - middle)
                guard distance <= reachSeconds, counts[bin] > 0 else { continue }
                if distance <= neighborhoodSeconds { near += counts[bin] }
                let weight = exp(-distance * distance / (2 * sigmaSeconds * sigmaSeconds))
                weighted += weight * sums[bin]
                weights += weight * Double(counts[bin])
            }
            guard near >= needed, weights > 0 else { return nil }
            return weighted / weights
        }
    }

    /// The stretches of neighboring columns that have a pitch. A column with none, which is a stretch that isn't
    /// learned or a rest longer than the neighborhood, is where one ends.
    public static func runs(_ columns: [Double?]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start: Int?
        for (column, value) in columns.enumerated() {
            if value != nil {
                start = start ?? column
            } else if let began = start {
                result.append(began..<column)
                start = nil
            }
        }
        if let began = start { result.append(began..<columns.count) }
        return result
    }

    /// The pitches the overview shows. The first range is from the 5th to the 95th percentile of the columns, with
    /// `margin` past each and at least `minimumSpan`. After that `previous` is kept for as long as it holds those
    /// percentiles, so adding learned stretches doesn't rescale what is on screen, and one stray column can't stretch
    /// it. When it doesn't, it grows to hold them with `growMargin` past each, and it never shrinks. Nil without a
    /// column that has a pitch and without a `previous`.
    public static func range(of columns: [Double?], keeping previous: PitchRange?) -> PitchRange? {
        let pitches = columns.compactMap { $0 }.sorted()
        guard !pitches.isEmpty else { return previous }
        let low = pitches[Int((Double(pitches.count - 1) * lowPercentile).rounded())]
        let high = pitches[Int((Double(pitches.count - 1) * highPercentile).rounded())]
        guard let previous else {
            return PitchRange(center: (low + high) / 2, span: max(high - low + 2 * margin, minimumSpan))
        }
        return PitchRange(
            low: previous.low <= low ? previous.low : low - growMargin,
            high: previous.high >= high ? previous.high : high + growMargin)
    }

    /// The stretches of a song of `duration` seconds still to learn, as Finish Learning would play them: the last
    /// second is left alone, and so is a gap shorter than the shortest worth a listen.
    public static func unlearned(duration: Double, learned: [SongSpan]) -> [SongSpan] {
        guard duration.isFinite, duration > 0 else { return [] }
        return SongSpans.gaps(
            in: SongSpan(0, max(0, duration - LearnedMelody.unlearnedTailSeconds)), learned: learned,
            minimum: LearnedMelody.minimumGapSeconds)
    }

    /// The stretches this listen has heard and the melody hasn't learned yet, which the learning panel draws as work in
    /// progress. A batch joins the learned stretches only once all of it has been heard and processed, so the learned
    /// line trails the position being heard. The band starts at the listen's own start, so a listen that finishes a
    /// song starts it mid-song and never at the end of an earlier learned stretch. Empty when the run isn't a listen,
    /// when nothing is heard, and until the position being heard passes the listen's start, which a listen that finishes a
    /// song reaches after its run-up.
    public static func working(purpose: RunPurpose?, heard: Double?, learned: [SongSpan]) -> [SongSpan] {
        guard case .listen(let span)? = purpose, let heard, heard > span.start else { return [] }
        return SongSpans.subtract([SongSpan(span.start, min(heard, span.end))], learned)
    }

    /// The song position the learning panel draws, and the position to remember for the next frame. While a silent listen
    /// wraps up (`TakePhase.finishing`) the run no longer hears the song, so its `live` position is nil, and the panel
    /// keeps drawing the last one it was given for that song and listen, so the band over what was heard and not yet
    /// learned and the marker don't vanish for the second or two it takes. A live position is drawn as it is. The
    /// remembered position is kept while the same listen of the same song goes on, in either phase of its run, and is
    /// dropped for any other song, listen, or phase, and once the run is over, so a later listen never starts from it.
    public static func heardPosition(
        live: Double?, remembered: ListenPosition?, songID: String, purpose: RunPurpose?, phase: TakePhase
    ) -> (heard: Double?, remembered: ListenPosition?) {
        guard case .listen(let span)? = purpose else { return (live, nil) }
        if let live { return (live, ListenPosition(songID: songID, span: span, heard: live)) }
        guard let remembered, remembered.songID == songID, remembered.span == span, phase == .running || phase == .finishing
        else { return (nil, nil) }
        return (phase == .finishing ? remembered.heard : nil, remembered)
    }

    /// Whether the learning panel says that the melody appears a minute at a time: a listen of the whole song is
    /// running and nothing is learned yet, so the strip has no melody line for the first minute or so. `duration` is the song's
    /// length, nil when it isn't known, which counts as a whole-song listen.
    public static func explainsFirstBatch(purpose: RunPurpose?, duration: Double?, learned: [SongSpan]?) -> Bool {
        guard case .listen? = purpose, learned?.isEmpty ?? true else { return false }
        return duration.map { purpose?.isFinishingListen(duration: $0) != true } ?? true
    }

    /// Where a dash pattern of `period` points starts after `seconds` of drifting forward, toward the position marker,
    /// at `speed` points a second. A dash pattern's phase is how far into the pattern the line starts, so the pattern
    /// moves forward as the phase shrinks.
    public static func dashPhase(seconds: Double, speed: Double, period: Double) -> Double {
        guard seconds.isFinite, period > 0 else { return 0 }
        let moved = (seconds * speed).truncatingRemainder(dividingBy: period)
        return moved <= 0 ? 0 : period - moved
    }
}

/// The last song position a silent listen was heard at, with the song and the stretch the listen covers, so a position
/// from one listen is never taken for another's.
public struct ListenPosition: Equatable, Sendable {
    public var songID: String
    public var span: SongSpan
    public var heard: Double

    public init(songID: String, span: SongSpan, heard: Double) {
        self.songID = songID
        self.span = span
        self.heard = heard
    }
}
