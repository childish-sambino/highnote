import Foundation
import Testing

@testable import HighnoteCore

@Suite struct LearnedNotesKeyTests {
    private static let melody = LearnedMelody(duration: 215)
    private static let first = SongClock(anchorTapHost: 1000, anchorSong: 0)
    private static let second = SongClock(anchorTapHost: 5000, anchorSong: 0)
    private static let whole = 0.0...214.0

    private static func key(
        _ clock: SongClock?, _ range: ClosedRange<Double> = whole, melody: LearnedMelody = melody, threshold: Double = 0.2
    ) -> LearnedNotesKey {
        LearnedNotesKey(clock: clock, melody: melody, threshold: threshold, songRange: range)
    }

    @Test func notesServeOneTakeAndNeverAnotherEvenWhereItStartsAtTheSameTime() throws {
        // A full run, whose clock is anchored after its first frame and whose song range is trimmed when it ends.
        let read = Self.key(nil)
        let anchored = try #require(LearnedNotesKey.keeping(read, for: Self.key(Self.first)))
        #expect(anchored.clock == Self.first && anchored.songRange == Self.whole)
        let ended = try #require(LearnedNotesKey.keeping(anchored, for: Self.key(Self.first, 0...45.5)))
        #expect(ended.songRange == Self.whole, "the range the notes were fitted to stays through the end of the take")

        // A practice of the first part starts where the full run did, with no clock until it is anchored.
        #expect(LearnedNotesKey.keeping(ended, for: Self.key(nil, 0...15.6)) == nil)
        #expect(LearnedNotesKey.keeping(ended, for: Self.key(Self.second, 0...15.6)) == nil)
        // Read again for the practice, the notes serve it as it is anchored, and then not the take after it.
        let practice = Self.key(nil, 0...15.6)
        let practiceAnchored = try #require(LearnedNotesKey.keeping(practice, for: Self.key(Self.second, 0...15.6)))
        #expect(LearnedNotesKey.keeping(practiceAnchored, for: Self.key(nil, 0...15.6)) == nil)
        #expect(LearnedNotesKey.keeping(practiceAnchored, for: Self.key(SongClock(anchorTapHost: 9000, anchorSong: 73), 0...15.6)) == nil)

        // A second full run on the same melody is a take of its own, unanchored at first and then anchored.
        #expect(LearnedNotesKey.keeping(ended, for: Self.key(nil)) == nil)
        #expect(LearnedNotesKey.keeping(ended, for: Self.key(Self.second)) == nil)
    }

    @Test func notesReadForAFrameWithNoClockOnlyServeTheSameRange() throws {
        // A take's range is trimmed only once it has a clock, so a shorter range after notes read with none is a
        // practice that starts where a take that never anchored did.
        let read = Self.key(nil)
        #expect(LearnedNotesKey.keeping(read, for: Self.key(nil, 0...45.5)) == nil)
        #expect(LearnedNotesKey.keeping(read, for: Self.key(Self.first, 0...45.5)) == nil)
        // The same range is the same take, with or without its clock by then.
        #expect(LearnedNotesKey.keeping(read, for: Self.key(nil)) != nil)
        #expect(LearnedNotesKey.keeping(read, for: Self.key(Self.first))?.clock == Self.first)
    }

    @Test func notesAreReadAgainWhenTheMelodyThresholdOrRangeIsNotTheOnesTheyWereReadFor() {
        var grown = Self.melody
        grown.learned = [SongSpan(0, 60)]
        let read = Self.key(Self.first)
        #expect(LearnedNotesKey.keeping(read, for: Self.key(Self.first, melody: grown)) == nil)
        #expect(LearnedNotesKey.keeping(read, for: Self.key(Self.first, threshold: 0.3)) == nil)
        #expect(LearnedNotesKey.keeping(Self.key(Self.first, 0...45.5), for: Self.key(Self.first)) == nil)
        #expect(LearnedNotesKey.keeping(read, for: Self.key(Self.first, 0.5...214)) == nil)

    }
}
