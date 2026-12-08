import Foundation

/// What the learned notes a take's pitch range was fitted to were read for, and whether they still serve a later frame.
///
/// The notes are the voiced notes of the melody over the take's song range. They serve the frames of one take: the
/// take's clock is anchored after its first frames, and its song range is trimmed when it ends, but the range the lane
/// shows stays where it was fitted. Another take never reads them again, whatever its melody and start, since a
/// practice take that starts where a full run started would otherwise be given the full run's range.
public struct LearnedNotesKey: Sendable, Equatable {
    /// The take's clock, nil until it is anchored.
    public var clock: SongClock?
    public var melody: LearnedMelody
    public var threshold: Double
    public var songRange: ClosedRange<Double>

    public init(clock: SongClock?, melody: LearnedMelody, threshold: Double, songRange: ClosedRange<Double>) {
        self.clock = clock
        self.melody = melody
        self.threshold = threshold
        self.songRange = songRange
    }

    /// The key to keep after a frame described by `frame`, when the notes read for `cached` serve it, and nil when they
    /// don't and have to be read again.
    ///
    /// The same take has the same melody and threshold, starts in the same place, and has the clock it had, or had none
    /// and has been anchored since. Its range ends no later when it had a clock, since that is what trims it, and ends
    /// where it did when it had none. The key kept has the frame's clock, so once a take is anchored the
    /// notes can't serve a take that begins unanchored, and the frame's melody, so a value equal in content but not
    /// sharing storage with the cached one is replaced and the next comparison is a pointer comparison again. It keeps
    /// the song range the notes were read for, which a take trims when it ends.
    public static func keeping(_ cached: LearnedNotesKey, for frame: LearnedNotesKey) -> LearnedNotesKey? {
        guard cached.clock == nil || cached.clock == frame.clock else { return nil }
        let end = frame.songRange.upperBound
        guard cached.songRange.lowerBound == frame.songRange.lowerBound,
            cached.clock == nil ? end == cached.songRange.upperBound : end <= cached.songRange.upperBound,
            cached.threshold == frame.threshold, cached.melody == frame.melody
        else { return nil }
        var kept = cached
        kept.clock = frame.clock
        kept.melody = frame.melody
        return kept
    }
}
