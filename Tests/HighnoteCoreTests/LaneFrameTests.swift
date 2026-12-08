import Foundation
import Testing

@testable import HighnoteCore

@Suite struct LaneFrameTests {
    /// The song's line, a held 60, as 10 ms frames from 0 to `end`.
    private static func flatTarget(end: Double = 10) -> [PitchPoint] {
        (0..<Int(end / 0.01)).map { PitchPoint(time: Double($0) * 0.01, midi: 60) }
    }

    /// Ten seconds of singer readings 187.5 a second at `midi`, the last voiced one `age` seconds before `now`.
    private static func singer(midi: Double, now: Double = 10, age: Double = 0.05) -> [PitchPoint] {
        let count = Int(10 / readingStep)
        return (0..<count).map { k in
            let time = now - 10 + Double(k) * readingStep
            return PitchPoint(time: time, midi: time <= now - age ? midi : nil)
        }
    }

    private static func frame(singer: [PitchPoint], target: [PitchPoint], now: Double = 10) -> LaneFrame {
        LaneFrame.make(LaneInput(now: now, from: now - 2.4, to: now + 3.6, singer: singer, target: target))
    }

    @Test func headDotUsesTheGradersRuleAndFades() throws {
        let target = Self.flatTarget(end: 13.6)

        // 30 cents sharp is inside the grader's 50, and 80 is outside, above or below.
        let inside = try #require(Self.frame(singer: Self.singer(midi: 60.3), target: target).head)
        #expect(inside.state == .inside && inside.opacity == 1 && abs(inside.midi - 60.3) < 1e-9)
        #expect(LaneSpeech.value(inside) == "On the melody")
        let above = try #require(Self.frame(singer: Self.singer(midi: 60.8), target: target).head)
        #expect(above.state == .outside && LaneSpeech.value(above) == "Above the melody")
        let below = try #require(Self.frame(singer: Self.singer(midi: 59.2), target: target).head)
        #expect(below.state == .outside && LaneSpeech.value(below) == "Below the melody")

        // An octave under, sung in tune, is drawn inside the band, where the grader counts it.
        let octave = try #require(Self.frame(singer: Self.singer(midi: 48.3), target: target).head)
        #expect(octave.state == .inside && abs(octave.midi - 60.3) < 1e-9)

        // The newest reading has no song reading within 30 ms, so the dot claims nothing.
        let noMelody = try #require(
            Self.frame(singer: Self.singer(midi: 60.3, age: 0.5), target: Self.flatTarget(end: 9.46)).head)
        #expect(noMelody.state == .noMelody && noMelody.offset == nil)
        #expect(LaneSpeech.value(noMelody) == "No melody right now")
        let near = try #require(
            Self.frame(singer: Self.singer(midi: 60.3, age: 0.5), target: Self.flatTarget(end: 9.52)).head)
        #expect(near.state == .inside)

        // A reading fades from 0.15 s old to gone at 0.6 s.
        let fading = try #require(Self.frame(singer: Self.singer(midi: 60.3, age: 0.3), target: target).head)
        #expect(abs(fading.opacity - 2 / 3) < 0.01)
        let old = Self.frame(singer: Self.singer(midi: 60.3, age: 0.7), target: target)
        #expect(old.head == nil)
        #expect(LaneSpeech.value(old.head) == "Not hearing you")
    }

    @Test func theOctaveNoteNeedsMostOfTheLastTwoSeconds() {
        let target = Self.flatTarget(end: 13.6)
        // An octave down for the last 3 s, in tune: 562 readings, of which the last 2 s count.
        var singer = Self.singer(midi: 60.2)
        let from = singer.count - Int(3 / readingStep)
        for k in from..<singer.count { singer[k].midi = singer[k].midi.map { $0 - 12 } }
        #expect(Self.frame(singer: singer, target: target).dominantShift == 12)
        // The octave up shows the other way round.
        for k in from..<singer.count { singer[k].midi = singer[k].midi.map { $0 + 24 } }
        #expect(Self.frame(singer: singer, target: target).dominantShift == -12)
        // On pitch there is nothing to say.
        #expect(Self.frame(singer: Self.singer(midi: 60.2), target: target).dominantShift == nil)

        // Under 150 matched readings in the window is too few, and 70% in one octave is too little.
        var brief = Self.singer(midi: 60.2)
        for k in (brief.count - 100)..<brief.count { brief[k].midi = brief[k].midi.map { $0 - 12 } }
        #expect(Self.frame(singer: brief, target: target).dominantShift == nil)
        var mixed = Self.singer(midi: 60.2)
        let window = Int(2 / readingStep)
        for k in (mixed.count - window)..<mixed.count where k % 10 < 3 { mixed[k].midi = mixed[k].midi.map { $0 - 12 } }
        #expect(Self.frame(singer: mixed, target: target).dominantShift == nil)
    }

    @Test func octaveNoteShowsOnceAndForAllPerTake() {
        var note = OctaveNote()
        #expect(note.update(now: 100, dominantShift: nil) == nil)
        #expect(note.update(now: 101, dominantShift: -12) == -12)
        #expect(note.update(now: 104, dominantShift: nil) == -12)
        #expect(note.update(now: 106.9, dominantShift: 0) == -12)
        #expect(note.update(now: 107.1, dominantShift: -12) == nil)
        // Back on pitch for a while and down again in the same take: it doesn't come back.
        #expect(note.update(now: 120, dominantShift: nil) == nil)
        #expect(note.update(now: 140, dominantShift: -12) == nil)
        #expect(ReportCopy.octaveNote(shift: -12) == "You're singing an octave higher. That counts.")
        // A new take starts afresh.
        note.reset()
        #expect(note.update(now: 5, dominantShift: 12) == 12)
        #expect(ReportCopy.octaveNote(shift: 12) == "You're singing an octave lower. That counts.")
    }
}
