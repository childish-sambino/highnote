import Foundation

/// A stretch of a song in seconds. It encodes as `[start, end]`, to 4 decimals.
public struct SongSpan: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double

    public init(_ start: Double, _ end: Double) {
        self.start = start
        self.end = end
    }

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        start = try container.decode(Double.self)
        end = try container.decode(Double.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode((start * 1e4).rounded() / 1e4)
        try container.encode((end * 1e4).rounded() / 1e4)
    }

    public var length: Double { end - start }
}

/// Set arithmetic on lists of spans. Empty spans are dropped from every result.
public enum SongSpans {
    /// Sorted, with touching and overlapping spans merged.
    public static func union(_ spans: [SongSpan]) -> [SongSpan] {
        var result: [SongSpan] = []
        for span in spans.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1].end = max(last.end, span.end)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// What is in `a` and not in `b`.
    public static func subtract(_ a: [SongSpan], _ b: [SongSpan]) -> [SongSpan] {
        let removed = union(b)
        var result: [SongSpan] = []
        for span in union(a) {
            var start = span.start
            for cut in removed where cut.end > start && cut.start < span.end {
                if cut.start > start { result.append(SongSpan(start, cut.start)) }
                start = max(start, cut.end)
            }
            if start < span.end { result.append(SongSpan(start, span.end)) }
        }
        return result
    }

    /// What is in both `a` and `b`.
    public static func intersect(_ a: [SongSpan], _ b: [SongSpan]) -> [SongSpan] {
        let left = union(a)
        let right = union(b)
        var result: [SongSpan] = []
        var i = 0
        var j = 0
        while i < left.count && j < right.count {
            let start = max(left[i].start, right[j].start)
            let end = min(left[i].end, right[j].end)
            if end > start { result.append(SongSpan(start, end)) }
            if left[i].end < right[j].end { i += 1 } else { j += 1 }
        }
        return result
    }

    /// The parts of `span` that `learned` doesn't cover and that last at least `minimum` seconds.
    public static func gaps(in span: SongSpan, learned: [SongSpan], minimum: Double) -> [SongSpan] {
        subtract([span], learned).filter { $0.length >= minimum }
    }

    public static func length(_ spans: [SongSpan]) -> Double {
        union(spans).reduce(0) { $0 + $1.length }
    }
}

/// A piece of audio to separate, and the stretch of it whose melody is stored. The rest of the audio is context
/// that gives the model something to hear on either side of the kept part.
public struct Excerpt: Sendable, Equatable {
    public var audio: SongSpan
    public var keep: [SongSpan]
    /// True for the last piece of a region of audio, which grows if more of the song arrives.
    public var lastInRegion: Bool

    public init(audio: SongSpan, keep: [SongSpan], lastInRegion: Bool) {
        self.audio = audio
        self.keep = keep
        self.lastInRegion = lastInRegion
    }
}

public enum ExcerptPlan {
    public static let maxSeconds = 60.0
    public static let contextSeconds = 5.0
    /// A stretch to learn shorter than this isn't worth separating.
    private static let minimumLearnSeconds = 0.5

    /// The longest run of audio `excerpts` plans for, a day.
    private static let maxPlannedSeconds = 86_400.0

    /// Cuts what is left to learn into excerpts of at most 60 s. Each has 5 s of audio around the part it keeps,
    /// and neighbors overlap by 5 s. `usable` is the audio the run has. A `usable` span that isn't forward and
    /// finite, or longer than a day, or a span to learn that isn't finite, plans nothing.
    public static func excerpts(toLearn: [SongSpan], usable: SongSpan) -> [Excerpt] {
        guard usable.start.isFinite, usable.end.isFinite, usable.start < usable.end,
            usable.length <= maxPlannedSeconds, toLearn.allSatisfy({ $0.start.isFinite && $0.end.isFinite })
        else { return [] }
        let pieces = SongSpans.intersect(toLearn, [usable]).filter { $0.length >= minimumLearnSeconds }
        let padded = pieces.map { SongSpan(max(usable.start, $0.start - contextSeconds), min(usable.end, $0.end + contextSeconds)) }
        let step = maxSeconds - contextSeconds
        var result: [Excerpt] = []
        for region in SongSpans.union(padded) {
            var j = 0
            while true {
                let start = region.start + step * Double(j)
                let last = start + maxSeconds >= region.end
                let end = last ? region.end : start + maxSeconds
                let keepStart = j == 0 ? region.start : start + contextSeconds / 2
                let keepEnd = last ? region.end : region.start + step * Double(j + 1) + contextSeconds / 2
                let keep = SongSpans.intersect([SongSpan(keepStart, keepEnd)], pieces)
                if !keep.isEmpty { result.append(Excerpt(audio: SongSpan(start, end), keep: keep, lastInRegion: last)) }
                if last { break }
                j += 1
            }
        }
        return result
    }

    /// The excerpts that can't change as more of the song arrives, which are all but the last of each region. A
    /// piece that isn't last steps from the region's start, so its audio is all in.
    public static func ready(_ excerpts: [Excerpt]) -> [Excerpt] {
        excerpts.filter { !$0.lastInRegion }
    }

    /// Where an excerpt's audio sits in a capture, for one run whose song time is `alignment` seconds behind the
    /// stored song's.
    ///
    /// `firstStoredFrame` is the index, on the stored 10 ms grid, of the first melody frame an extractor returns
    /// for the cut, and `startSong` is the run's own song time of the cut's first sample. The cut starts on a grid
    /// frame, so frame i of the extractor's output lands on grid frame `firstStoredFrame + i`. When the audio
    /// before the capture's first frame is missing, the cut starts at the first grid frame the capture has. The
    /// result is nil when less than one second of audio is left.
    public static func captureFrames(for excerpt: Excerpt, capture: TapCapture, clock: SongClock, alignment: Double)
        -> (frames: Range<Int>, firstStoredFrame: Int, startSong: Double)?
    {
        let rate = capture.sampleRate
        let captured = capture.frameCount
        guard captured > 0 else { return nil }
        let grid = MelodyLine.frameSeconds
        let firstFrameSong = clock.song(tapHost: capture.host(ofFrame: 0))
        guard var k0 = Numeric.int(excerpt.audio.start / grid, .up),
            let capturedFrom = Numeric.int((firstFrameSong + alignment) / grid, .up)
        else { return nil }
        k0 = max(k0, capturedFrom)
        guard let first = Numeric.int(capture.frame(atHost: clock.tapHost(song: Double(k0) * grid - alignment))),
            let end = Numeric.int(capture.frame(atHost: clock.tapHost(song: excerpt.audio.end - alignment)), .down)
        else { return nil }
        let last = min(captured, end)
        let lower = max(0, first)
        guard last - lower >= Int(rate) else { return nil }
        let startSong = clock.song(tapHost: capture.host(ofFrame: Double(lower)))
        return (lower..<last, k0, startSong)
    }
}

/// How much of a run's audio a song's melody can be learned from.
public enum HeardSpan {
    /// Audio this close to either end of what a run heard is dropped, since a fade or a stop can leave it unusable.
    public static let edgeTrimSeconds = 0.5
    /// A run that landed within this many seconds of the start counts as having started at the start.
    public static let songStartSlack = 1.0

    /// The stretch of song a run heard well, in song seconds. `landed` is where the run began. It starts half a
    /// second after the first sound, or at 0 when the run began at the start of the song. It ends half a second
    /// before the earliest of the capture's end, the last time the player was known to be playing, and a trailing
    /// run of silence, or at `duration` when the run reached the song's end. Nil when there was no sound or no
    /// time between the two.
    public static func usable(
        landed: Double, firstSound: Double?, end: Double, silenceFrom: Double?, trustedUntil: Double,
        reachedSongEnd: Bool, duration: Double
    ) -> SongSpan? {
        guard let firstSound, firstSound.isFinite, landed.isFinite, end.isFinite, trustedUntil.isFinite,
            silenceFrom?.isFinite ?? true, duration.isFinite
        else { return nil }
        let start = landed < songStartSlack ? 0 : firstSound + edgeTrimSeconds
        let stop = reachedSongEnd ? duration : min(end, trustedUntil, silenceFrom ?? .infinity) - edgeTrimSeconds
        let span = SongSpan(max(0, start), min(duration, stop))
        return span.start < span.end ? span : nil
    }
}
