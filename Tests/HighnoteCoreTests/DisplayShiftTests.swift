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

    /// Seven semitones under the song, rising into it over a fifth of a second, as a scoop after a rest does.
    private static func scoop(_ time: Double, from start: Double, to goal: Double) -> Double {
        let along = min(max((time - start) / 0.2, 0), 1)
        return 57 + (goal - 57) * along
    }

    @Test func aScoopFromSevenUnderIsDrawnInTheNoteItEndsInFromItsFirstReading() {
        // Two stretches, each after a rest, scooping from 7 under into the note and holding in tune.
        func pitch(_ time: Double) -> Double? {
            if time < 1 || (2..<2.1).contains(time) { return nil }
            let start = time < 2 ? 1.0 : 2.1
            return Self.scoop(time, from: start, to: 64) + 0.2 * sin(2 * Double.pi * 6 * time)
        }
        let result = Self.trace(pitch)
        // Each stretch's first reading asks for the octave above, and is not inside.
        let firsts = result.singer.indices.filter { index in
            result.singer[index].midi != nil && (index == 0 || result.singer[index - 1].midi == nil)
        }
        #expect(firsts.count == 2)
        #expect(firsts.allSatisfy { result.matches[$0]?.shift == 12 && result.matches[$0]?.inside == false })
        #expect(result.shifts.compactMap { $0 }.allSatisfy { $0 == 0 })
        let insideDrawnElsewhere = result.singer.indices.filter { index in
            result.matches[index]?.inside == true && result.shifts[index] != result.matches[index]?.shift
        }
        #expect(insideDrawnElsewhere.isEmpty)
    }

    @Test func aScoopThatSettlesOutsideTheNoteIsRedrawnOnceTheOtherOctaveHasBeenAskedForAQuarterSecond() {
        // From 7 under to 2 under over 0.2 s, held there, never inside. The readings during the wait are drawn with the
        // rest of the stretch.
        let result = Self.trace { $0 < 1 ? nil : Self.scoop($0, from: 1, to: 62) }
        let stretch = result.singer.indices.filter { result.singer[$0].midi != nil }
        let first = try! #require(stretch.first)
        #expect(result.matches[first]?.shift == 12)
        #expect(result.matches.compactMap { $0 }.allSatisfy { !$0.inside })
        let asking = try! #require(stretch.first { result.matches[$0]?.shift == 0 })
        let waitEnds = result.singer[asking].time + BandTrace.shiftHoldSeconds
        let during = stretch.filter { result.singer[$0].time < waitEnds }
        #expect(during.count > 40)
        #expect(stretch.allSatisfy { result.shifts[$0] == 0 })
    }

    @Test func aStretchThatStaysSevenUnderKeepsTheOctaveAndAGlideAwayFromItChangesTheShiftOnlyFromAQuarterSecondAfterCrossing() {
        // Seven under for a second, confirmed up an octave by a quarter second of agreement, then a glide to two under
        // over a second.
        let result = Self.trace { time in
            if time < 1 { return nil }
            let along = min(max(time - 2, 0), 1)
            return 57 + 5 * along
        }
        let stretch = result.singer.indices.filter { result.singer[$0].midi != nil }
        #expect(result.matches.compactMap { $0 }.allSatisfy { !$0.inside })
        let crossing = try! #require(stretch.first { result.singer[$0].time > 2 && result.matches[$0]?.shift == 0 })
        let at = result.singer[crossing].time
        #expect(at < 2.4)
        let wrong = stretch.filter { result.shifts[$0] != (result.singer[$0].time >= at + BandTrace.shiftHoldSeconds ? 0 : 12) }
        #expect(wrong.isEmpty, "\(wrong.count) readings drawn in the wrong octave, crossing at \(at)")
    }

    @Test func aShortStretchThatIsNeverConfirmedKeepsItsFirstShift() {
        // Seven under for 0.1 s and then five and a half under for 0.1 s: the other octave is asked for, but not for
        // a quarter second, and the singer is never inside.
        let result = Self.trace { time in
            if time < 1 || time >= 1.2 { return nil }
            return time < 1.1 ? 57 : 58.5
        }
        let stretch = result.singer.indices.filter { result.singer[$0].midi != nil }
        #expect(stretch.contains { result.matches[$0]?.shift == 0 })
        #expect(stretch.allSatisfy { result.shifts[$0] == 12 })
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
        // The scoop into the stretch after the rest asks for the octave above at first and is drawn in the note's.
        let scooping = singer.indices.filter { singer[$0].midi != nil && rough.scoop.contains(singer[$0].time) }
        let firstScooping = try! #require(scooping.first)
        #expect(matches[firstScooping]?.shift == 12)
        #expect(scooping.allSatisfy { shifts[$0] == 0 })
    }
}
