import Foundation
import Testing

@testable import HighnoteCore

@Suite struct LaneRangeTests {
    /// A 600 s melody at 10 ms frames that wanders between 55 and 74, with 0.1% of its frames at 90.
    private static let melody: [Double] = (0..<60_000).map { k in
        if k % 1000 == 500 { return 90 }
        return 64.5 + 9.5 * sin(Double(k) * 0.0021) * cos(Double(k) * 0.00037)
    }

    @Test func takeRangeFramesTheMelodyAndKeepsTheBandReadable() throws {
        let sorted = Self.melody.sorted()
        let median = sorted[sorted.count / 2]
        let whole = try #require(LaneRange.fitting(Self.melody, height: 685))
        #expect(whole.high < 90)
        #expect(whole.span >= LaneRange.minimumSpan)
        #expect(LaneRange.fitting(Self.melody + [.nan, .infinity, -.infinity], height: 685) == whole)
        let covered = Self.melody.filter { $0 >= whole.low && $0 <= whole.high }.count
        #expect(Double(covered) / Double(Self.melody.count) >= 0.96)

        var cutHeights: [Double] = []
        for height in [300.0, 365, 685] {
            let range = try #require(LaneRange.fitting(Self.melody, height: height))
            #expect(LaneRange.pointsPerSemitone(range, height: height) >= LaneRange.minimumBandPoints - 1e-9)
            if abs(range.span - height / LaneRange.minimumBandPoints) < 1e-9 {
                cutHeights.append(height)
                #expect(abs(range.center - median) < 1e-9)
            } else {
                #expect(abs(range.span - whole.span) < 1e-9)
            }
        }
        // Only the shortest lane is too short for the whole take's range.
        #expect(cutHeights == [300])

        // A part is a few seconds of the song, so its range is tighter than the take's.
        let part = Array(Self.melody[10_000..<12_400])
        let zoomed = try #require(LaneRange.fitting(part, height: 685))
        #expect(zoomed.span < whole.span)
        #expect(zoomed.span >= LaneRange.minimumSpan)
        #expect(LaneRange.fitting([], height: 685) == nil)
    }

    /// 2,000 frames of a part's notes, walking up and down between `low` and `high` with the ends held for a twentieth of
    /// the frames each, so the 2nd and 98th percentiles are the ends.
    private static func part(low: Double, high: Double) -> [Double] {
        (0..<2_000).map { k in
            if k < 100 { return low }
            if k >= 1_900 { return high }
            return low + (high - low) * abs(sin(Double(k) * 0.011))
        }
    }

    @Test func aReportPlotShowsAPartAnOctaveAndAHalfTallWholeInAShortLaneAndTheLaneStillCutsIt() throws {
        // 12.5 semitones of song is 16.5 with the margins, in a lane of 140 points.
        let notes = Self.part(low: 60, high: 72.5)
        let median = notes.sorted()[notes.count / 2]
        let whole = try #require(LaneRange.fitting(notes, height: 140, minimumBandPoints: ReportPlot.minimumBandPoints))
        #expect(abs(whole.span - 16.5) < 1e-9)
        #expect(abs(whole.low - 58) < 1e-9 && abs(whole.high - 74.5) < 1e-9)
        #expect(LaneRange.pointsPerSemitone(whole, height: 140) >= ReportPlot.minimumBandPoints)

        // With the lane's own minimum the same part is cut to the tallest range that keeps a band of 16 points.
        let cut = try #require(LaneRange.fitting(notes, height: 140))
        #expect(abs(cut.span - 8.75) < 1e-9)
        #expect(abs(cut.center - median) < 1e-9)
    }

    @Test func aPartTooTallEvenForTheReportPlotsBandIsStillCutAroundItsMedian() throws {
        let notes = Self.part(low: 48, high: 78)
        let median = notes.sorted()[notes.count / 2]
        let range = try #require(LaneRange.fitting(notes, height: 140, minimumBandPoints: ReportPlot.minimumBandPoints))
        #expect(abs(range.span - 140 / ReportPlot.minimumBandPoints) < 1e-9)
        #expect(abs(range.center - median) < 1e-9)
    }

    @Test func theMedianNeedsNoSortAndStaysWithinAQuarterSemitone() throws {
        let sorted = Self.melody.sorted()
        let counted = try #require(LaneRange.median(Self.melody))
        #expect(abs(counted - sorted[sorted.count / 2]) <= 0.25)
        #expect(LaneRange.median([]) == nil)
    }

    @Test func followingNeverDriftsOnASteadyMelody() {
        let height = 365.0
        var range = LaneRange.following(nil, recentMedian: 60, height: height)
        #expect(range.span == LaneRange.followSpan)
        var changes = 0
        for k in 1..<200 {
            let next = LaneRange.following(range, recentMedian: 60 + 3 * sin(Double(k)), height: height)
            if next != range { changes += 1 }
            range = next
        }
        #expect(changes == 0)

        // The melody moves to around 72 from the 100th second on.
        changes = 0
        for k in 100..<200 {
            let next = LaneRange.following(range, recentMedian: 72 + 3 * sin(Double(k)), height: height)
            if next != range { changes += 1 }
            range = next
        }
        #expect(changes == 1)
        #expect(abs(range.center - 72) <= 3)

        // A short lane cuts the span so the band keeps its thickness.
        #expect(LaneRange.following(nil, recentMedian: 60, height: 200).span == 200 / LaneRange.minimumBandPoints)
    }
}
