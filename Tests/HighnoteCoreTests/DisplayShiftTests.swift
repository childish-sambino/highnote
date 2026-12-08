import Foundation
import Testing

@testable import HighnoteCore

@Suite struct DisplayShiftTests {
    /// The song holds 64 for 6 s, and the singer is at the mic's rate from 0.5 s to 5.5 s, `pitch` giving each reading.
    private static func trace(_ pitch: (Double) -> Double?) -> (singer: [PitchPoint], matches: [BandMatch?], shifts: [Double?]) {
        let line = VoicedLine((0..<600).map { PitchPoint(time: Double($0) * 0.01, midi: 64) })
        let singer = (0..<Int(5 / readingStep)).map { k -> PitchPoint in
            let time = 0.5 + Double(k) * readingStep
            return PitchPoint(time: time, midi: pitch(time))
        }
        let matches = BandTrace.matches(singer, target: line)
        return (singer, matches, BandTrace.shifts(singer, matches: matches))
    }

    @Test func aDipBetweenNotesDrawsInTheOctaveTheLineWasIn() {
        // The singer is two semitones under the song, dips to seven under for a tenth of a second, and comes back. The
        // per-reading fold puts the dip an octave up, five over the song.
        let result = Self.trace { time in
            let dip = (2.0..<2.1).contains(time)
            return 62 - (dip ? 5 : 0) + 0.2 * sin(2 * Double.pi * 6 * time)
        }
        let folded = result.matches.compactMap { $0 }.filter { $0.shift != 0 }
        #expect(folded.count > 15, "the dip folds up in \(folded.count) readings")
        #expect(result.shifts.allSatisfy { $0 == 0 })
    }

    @Test func aSingerAnOctaveUnderIsDrawnThereFromTheFirstReadingInTuneOrNot() {
        let inTune = Self.trace { 52 + 0.2 * sin(2 * Double.pi * 6 * $0) }
        #expect(inTune.shifts.allSatisfy { $0 == 12 })
        // Two semitones off at the stretch's start, and not inside the song's note.
        let off = Self.trace { 50 + 0.2 * sin(2 * Double.pi * 6 * $0) }
        #expect(off.matches.compactMap { $0 }.allSatisfy { !$0.inside })
        #expect(off.shifts.allSatisfy { $0 == 12 })
    }

    @Test func aSingerWhoGlidesToTheOtherSideOfTheSongChangesQuarterOfASecondAfterCrossing() {
        // From two under to eight under over 1.5 s, with no raw jump, and then held for a second and a half. The fold
        // flips as the line passes six under.
        let result = Self.trace { time in
            let along = min(max((time - 0.5) / 1.5, 0), 1)
            return 62 - 6 * along
        }
        let crossing = result.singer.indices.first { result.matches[$0]?.shift == 12 }.map { result.singer[$0].time }
        let at = try! #require(crossing)
        #expect(at > 1.2 && at < 1.8)
        let wrong = zip(result.singer, result.shifts).filter { reading, shift in
            shift != (reading.time >= at + BandTrace.shiftHoldSeconds ? 12 : 0)
        }
        #expect(wrong.isEmpty, "\(wrong.count) readings drawn in the wrong octave, crossing at \(at)")
    }

    @Test func aSingerHoveringNearSixUnderNeverAlternatesTheDrawnOctave() {
        // The per-reading fold flips every few readings, and the drawn shift stays put.
        let result = Self.trace { 58 + 0.4 * sin(2 * Double.pi * 4 * $0) }
        let asked = result.matches.compactMap { $0?.shift }
        let flips = zip(asked, asked.dropFirst()).filter { $0 != $1 }.count
        #expect(flips > 20, "the fold alternates \(flips) times")
        #expect(Set(result.shifts.compactMap { $0 }).count == 1)
    }

    @Test func aReadingInsideAtAnotherOctaveTakesThatOctaveAtOnce() {
        // Three under for a second, then an octave under the song and in tune: nine semitones down, so no jump.
        let result = Self.trace { $0 < 2 ? 61 : 52 }
        let firstInside = try! #require(result.singer.indices.first { result.matches[$0]?.inside == true })
        #expect(result.matches[firstInside]?.shift == 12)
        #expect(result.shifts[firstInside - 1] == 0)
        #expect(result.shifts[firstInside] == 12)
    }

    @Test func aGapOrAJumpStartsAStretchWhoseFirstMatchTakesItsOwnShift() {
        // A stretch of readings two under, then 0.1 s of silence, then readings an octave and two under, which are not
        // inside and are drawn an octave up from their first reading.
        let result = Self.trace { time in
            if time < 2 { return 62 }
            if time < 2.1 { return nil }
            return 50
        }
        #expect(result.shifts.compactMap { $0 }.filter { $0 == 0 }.count > 250)
        let late = result.singer.indices.filter { result.singer[$0].time >= 2.1 && result.singer[$0].midi != nil }
        #expect(late.count > 500 && late.allSatisfy { result.shifts[$0] == 12 })
    }

    @Test func theGradeIsTheGradersWhateverTheDrawnOctave() {
        let rough = roughPart()
        let singer = rough.singerPoints
        let matches = BandTrace.matches(singer, target: VoicedLine(rough.targetPoints))
        let shifts = BandTrace.shifts(singer, matches: matches)
        let measure = TakeScorer.measure(rough.section, singer: rough.singer, target: rough.target)
        let inside = singer.indices.filter { index in
            matches[index]?.inside == true && rough.section.lines.contains { $0.start <= singer[index].time && singer[index].time < $0.end }
        }.count
        #expect(inside == Int((measure.inTune * Double(measure.covered)).rounded()))
        // Some readings are drawn in another octave from the one they matched in, and none of them is inside.
        let moved = singer.indices.filter { matches[$0] != nil && shifts[$0] != matches[$0]?.shift }
        #expect(!moved.isEmpty && moved.allSatisfy { matches[$0]?.inside == false })
    }
}
