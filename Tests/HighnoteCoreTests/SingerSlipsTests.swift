import Foundation
import Testing

@testable import HighnoteCore

@Suite struct SingerSlipsTests {
    /// A band held at 60 for 4 s, and a singer at 187.5 readings a second from 0.5 to 3.5 s a little under it. The
    /// readings in `stretch` are at `during`, which is where they are in the singer's own octave, and the ones after
    /// `stretch` go to `after` when it is given. `unvoicedBefore` blanks the 8 ms before the stretch.
    private static func slips(
        elsewhere: Double = 59.67, during: Double, stretch: ClosedRange<Double> = 1.9...2.05, after: Double? = nil,
        unvoicedBefore: Bool = false
    ) -> (singer: [PitchPoint], marked: [Bool]) {
        let band = (0..<400).map { PitchPoint(time: Double($0) * 0.01, midi: 60) }
        let singer = (0..<Int(3 / readingStep)).map { k -> PitchPoint in
            let time = 0.5 + Double(k) * readingStep
            let wobble = 0.3 * sin(2 * Double.pi * 6 * time)
            if unvoicedBefore, time >= stretch.lowerBound - 0.008, time < stretch.lowerBound {
                return PitchPoint(time: time, midi: nil)
            }
            if stretch.contains(time) { return PitchPoint(time: time, midi: during + wobble) }
            if let after, time > stretch.upperBound { return PitchPoint(time: time, midi: after + wobble) }
            return PitchPoint(time: time, midi: elsewhere + wobble)
        }
        let line = VoicedLine(band)
        let matches = BandTrace.matches(singer, target: line)
        let shifts = BandTrace.shifts(singer, matches: matches)
        return (singer, SingerSlips.find(singer, matches: matches, shifts: shifts, line: line))
    }

    private static func marked(_ result: (singer: [PitchPoint], marked: [Bool])) -> [Int] {
        result.marked.indices.filter { result.marked[$0] }
    }

    @Test func aDetectorSlipIsMarkedReadingForReading() {
        let result = Self.slips(during: 59.67 - 19.02, unvoicedBefore: true)
        let inside = result.singer.indices.filter { (1.9...2.05).contains(result.singer[$0].time) }
        #expect(inside.count > 25)
        #expect(Self.marked(result) == inside)
    }

    @Test func aSlipOfAHalfSecondAndMoreIsASungNoteAndIsDrawn() {
        #expect(Self.marked(Self.slips(during: 59.67 - 19.02, stretch: 1.9...2.7)).isEmpty)
    }

    @Test func aStretchThatLandsNearTheBandIsDrawnWhateverItsNeighborsDo() {
        #expect(Self.marked(Self.slips(elsewhere: 43, during: 60.5)).isEmpty)
    }

    @Test func anOctaveSlipWhileSingingLowFoldsBackIntoPlaceAndIsDrawn() {
        #expect(Self.marked(Self.slips(elsewhere: 56, during: 44)).isEmpty)
    }

    @Test func aStretchThatTheLineDoesNotComeBackFromIsDrawn() {
        // After it the singer holds 56, 15 under the stretch and 3.67 under where the line was.
        #expect(Self.marked(Self.slips(during: 41, after: 56)).isEmpty)
    }

    @Test func aRealFifthDownThatNoJumpEnteredOrLeftIsDrawn() {
        #expect(Self.marked(Self.slips(during: 52.67)).isEmpty)
    }

    @Test func theRoughPartsSlipIsTheOnlyOne() {
        let rough = roughPart()
        let singer = rough.singerPoints
        let line = VoicedLine(rough.targetPoints)
        let matches = BandTrace.matches(singer, target: line)
        let slips = SingerSlips.find(
            singer, matches: matches, shifts: BandTrace.shifts(singer, matches: matches), line: line)
        let expected = singer.indices.filter { singer[$0].midi != nil && rough.slip.contains(singer[$0].time) }
        #expect(expected.count == 28)
        #expect(slips.indices.filter { slips[$0] } == expected)
    }
}
