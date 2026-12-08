import Foundation

/// A song's melody as Highnote has learned it: one entry per 10 ms of song time, and the stretches of the song those
/// entries were learned for. It holds numbers only. Frame k is song time k × 0.01 s, and it is `nil` when the
/// frame isn't learned or its salience peak was at or below `MelodyLine.floor`.
public struct LearnedMelody: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    /// The longest song a melody is kept for: four hours.
    static let maxSeconds = 14_400.0
    /// More stretches than learning a song could make, so a file claiming more is damaged or edited.
    static let maxSpans = 10_000
    /// Learning leaves the last second of a song alone.
    static let unlearnedTailSeconds = 1.0
    /// A gap shorter than this isn't worth a listen.
    static let minimumGapSeconds = 3.0

    public var version = LearnedMelody.currentVersion
    public var duration: Double
    public var learned: [SongSpan]
    public var frames: [MelodyFrame?]

    /// A melody with nothing learned yet.
    public init(duration: Double) {
        self.duration = duration
        learned = []
        frames = [MelodyFrame?](repeating: nil, count: Self.frameCount(duration: duration))
    }

    /// How many frames a melody of `duration` seconds holds, or 0 when `duration` isn't a usable length.
    public static func frameCount(duration: Double) -> Int {
        guard duration.isFinite, duration >= 0, duration <= maxSeconds else { return 0 }
        return Numeric.int(duration / MelodyLine.frameSeconds, .up) ?? 0
    }

    /// The frames whose times fall in `span`, clamped to the frames there are.
    func frameRange(of span: SongSpan) -> Range<Int> {
        guard span.start.isFinite, span.end.isFinite,
            let lower = Numeric.int(span.start / MelodyLine.frameSeconds - 1e-6, .up),
            let upper = Numeric.int(span.end / MelodyLine.frameSeconds - 1e-6, .up)
        else { return 0..<0 }
        let low = min(max(lower, 0), frames.count)
        let high = min(max(upper, low), frames.count)
        return low..<high
    }

    /// True when at most `slack` seconds of `span` are still unlearned.
    public func covers(_ span: SongSpan, slack: Double = 0.5) -> Bool {
        SongSpans.length(SongSpans.subtract([span], learned)) <= slack
    }

    /// What is left to learn: the unlearned stretches of the song, apart from its last second, that last 3 s or more.
    public func remaining() -> [SongSpan] {
        SongSpans.gaps(
            in: SongSpan(0, max(0, duration - Self.unlearnedTailSeconds)), learned: learned,
            minimum: Self.minimumGapSeconds)
    }

    public var remainingSeconds: Double {
        SongSpans.length(remaining())
    }

    /// The learned frames from `from` to `to` as points in song time. A frame whose peak is at or below `threshold`
    /// is a point with no pitch, and a frame that isn't learned is left out.
    public func points(from: Double, to: Double, threshold: Double) -> [SongPoint] {
        guard from.isFinite, to.isFinite, from < to else { return [] }
        var result: [SongPoint] = []
        for span in SongSpans.intersect(learned, [SongSpan(from, to)]) {
            for k in frameRange(of: span) {
                let frame = frames[k]
                let voiced = frame.flatMap { $0.peak > threshold ? $0.midi : nil }
                result.append(SongPoint(song: Double(k) * MelodyLine.frameSeconds, midi: voiced))
            }
        }
        return result
    }

    /// Stores `frames`, whose first one is frame `firstFrame` of the song, for the stretches in `keep` that aren't
    /// learned yet. Frames that are learned already are never overwritten. A stretch is learned as whole frames, and
    /// only where `frames` reaches. Returns the stretches that were newly learned.
    @discardableResult
    public mutating func merge(_ frames: [MelodyFrame?], firstFrame: Int, keep: [SongSpan]) -> [SongSpan] {
        guard firstFrame >= 0 else { return [] }
        let reach = SongSpan(
            Double(firstFrame) * MelodyLine.frameSeconds,
            Double(firstFrame + frames.count) * MelodyLine.frameSeconds)
        let wanted = SongSpans.subtract(SongSpans.intersect(keep, [reach]), learned)
        var added: [SongSpan] = []
        for span in wanted {
            let range = frameRange(of: span)
            let usable = max(range.lowerBound, firstFrame)..<min(range.upperBound, firstFrame + frames.count)
            guard usable.lowerBound < usable.upperBound else { continue }
            for k in usable { self.frames[k] = frames[k - firstFrame] }
            added.append(
                SongSpan(
                    Double(usable.lowerBound) * MelodyLine.frameSeconds,
                    Double(usable.upperBound) * MelodyLine.frameSeconds))
        }
        learned = SongSpans.union(learned + added)
        return added
    }
}

extension LearnedMelody {
    /// The melody when every number in it can be used safely and it belongs to `track`, else nil. Frames outside the
    /// learned stretches are cleared.
    func validated(for track: TrackInfo) -> LearnedMelody? {
        guard version == Self.currentVersion, duration.isFinite, duration > 10, duration <= Self.maxSeconds,
            track.duration.isFinite, abs(duration - track.duration) <= 0.5,
            learned.count <= Self.maxSpans, frames.count == Self.frameCount(duration: duration)
        else { return nil }
        var previousEnd = 0.0
        for span in learned {
            guard span.start.isFinite, span.end.isFinite, span.start >= previousEnd, span.start < span.end,
                span.end <= duration + 0.01
            else { return nil }
            previousEnd = span.end
        }
        // A number that isn't a number fails every one of these comparisons.
        for case let frame? in frames {
            guard (0...200).contains(frame.midi), frame.peak > 0, frame.peak <= 1.001 else { return nil }
        }
        var kept = self
        kept.frames = [MelodyFrame?](repeating: nil, count: frames.count)
        for span in learned {
            for k in frameRange(of: span) { kept.frames[k] = frames[k] }
        }
        return kept
    }
}
