import Foundation
import Testing

@testable import HighnoteCore

@Suite struct ReportPlotTests {
    /// A part of 24 s with four lyric lines and a rest between the second and third.
    private static let section = SongSection(
        id: 3, start: 76, end: 100,
        lines: [
            LineWindow(start: 76, end: 82), LineWindow(start: 82, end: 88), LineWindow(start: 90, end: 95),
            LineWindow(start: 95, end: 100),
        ])

    private static let target: [SongPoint] = (7_000..<11_000).map {
        SongPoint(song: Double($0) * 0.01, midi: wholeSongMelody(Double($0) * 0.01))
    }

    /// A try at the mic's rate, an octave under the song: 30% of it three semitones off in stretches of a fifth of a
    /// second, with 5% of the readings unvoiced and 60 single readings that slip far off, as a pitch detector's do. It
    /// is sung from 74 s to 102 s, so it runs through the margins and the rest between lines as well as the lines.
    private static let singer: [SongPoint] = {
        var random = SeededRandom(seed: 11)
        var off = false
        var points = (0..<Int(28 / readingStep)).map { k -> SongPoint in
            let song = 74 + Double(k) * readingStep
            if k % 37 == 0 { off = random.unit() < 0.3 }
            guard random.unit() >= 0.05, let note = wholeSongMelody(song) else { return SongPoint(song: song, midi: nil) }
            return SongPoint(song: song, midi: note - 12 + (off ? 3 : 0.2 * sin(song * 4)))
        }
        for g in 0..<60 {
            let at = Int(random.unit() * Double(points.count - 2))
            points[at].midi = points[at].midi.map { $0 + (g % 2 == 0 ? -19 : 12) }
        }
        return points
    }()

    /// How many readings the grader counted as in tune, and how many it heard, with the take's readings as given.
    private static func graded(_ singer: [SongPoint]) -> (inside: Int, heard: Int) {
        let measure = TakeScorer.measure(section, singer: singer, target: target)
        return (Int((measure.inTune * Double(measure.covered)).rounded()), measure.covered)
    }

    /// The columns the plot should paint Mint, worked out from the plot's own readings and the part's lines with the
    /// grader's matcher and not the plot's: a column is Mint when at least half of the readings inside a lyric line
    /// that a song reading matched are within the in-tune limit once their octave is folded.
    private static func expectedMint(_ plot: ReportPlot, count: Int) -> [Bool] {
        let line = VoicedLine(
            Self.target.compactMap { point in
                point.song >= plot.from && point.song <= plot.to ? PitchPoint(time: point.song, midi: point.midi) : nil
            })
        var counted = [Int](repeating: 0, count: count)
        var inside = [Int](repeating: 0, count: count)
        let width = (plot.to - plot.from) / Double(count)
        for reading in plot.singer {
            guard let midi = reading.midi,
                Self.section.lines.contains(where: { $0.start <= reading.time && reading.time < $0.end }),
                let index = line.nearest(to: reading.time)
            else { continue }
            let column = min(Int((reading.time - plot.from) / width), count - 1)
            counted[column] += 1
            if abs(TakeScorer.fold((midi - line.midis[index]) * 100)) <= TakeScorer.inTuneCents { inside[column] += 1 }
        }
        return (0..<count).map { counted[$0] > 0 && 2 * inside[$0] >= counted[$0] }
    }

    @Test func theMintColumnsAreTheOnesTheGradersMatcherCountedInTuneInsideTheLyricLines() {
        // A try graded against the mix: the singer stays where the take put it, whatever the alignment says.
        let mix = ReportPlot.make(section: Self.section, singer: Self.singer, target: Self.target, learned: nil, alignment: 0.03)
        // A try graded against the learned line: the singer is moved by the alignment onto the melody's time.
        let aligned = ReportPlot.make(section: Self.section, singer: Self.singer, target: [], learned: Self.target, alignment: 0.03)
        #expect(mix.singer.first?.time == Self.singer.first { $0.song >= 75 }?.song)
        #expect(aligned.singer.first?.time == Self.singer.first { $0.song + 0.03 >= 75 }.map { $0.song + 0.03 })

        for plot in [mix, aligned] {
            // Both the width a window gives and the narrower columns of a wide plot.
            for count in [250, 500] {
                let painted = plot.columns(count: count)
                let expected = Self.expectedMint(plot, count: count)
                #expect(expected.filter { $0 }.count > 40 && expected.filter { !$0 }.count > 40)
                let wrong = zip(painted.mint, expected).filter { $0 != $1 }.count
                #expect(wrong == 0, "\(wrong) of \(count) columns painted Mint or not against the grader's matcher")
                // No Mint column is outside the lines, though the singer sang through the margins and the rest.
                let outside = (painted.mintRuns + painted.mintMoveRuns).flatMap { Array($0) }.filter { column in
                    let start = painted.start(of: column)
                    return !Self.section.lines.contains { $0.start < start + painted.columnSeconds && start < $0.end }
                }
                #expect(outside.isEmpty, "\(outside.count) Mint columns outside the lyric lines")
            }
        }

        // What the grader counted as in tune is what the plot counts, reading by reading.
        for (plot, singer) in [
            (mix, Self.singer), (aligned, Self.singer.map { SongPoint(song: $0.song + 0.03, midi: $0.midi) }),
        ] {
            let grade = Self.graded(singer)
            let marked = plot.singer.indices.filter { plot.counted[$0] && plot.trace.matches[$0]?.inside == true }.count
            #expect(grade.heard > 3_000 && grade.inside > 1_000 && grade.inside < grade.heard)
            #expect(marked == grade.inside, "the plot counts \(marked), the grader counted \(grade.inside)")
        }

        // The plot shows the part and a second either side of it.
        #expect(aligned.from == 75 && aligned.to == 101)
        #expect(aligned.singer.allSatisfy { $0.time >= 75 && $0.time <= 101 })
        #expect(aligned.trace.band.allSatisfy { run in run.allSatisfy { $0.time >= 75 && $0.time <= 101 } })
    }

    @Test func aDetectorSlipIsLeftOffTheLineAndTheGradeStillCountsIt() {
        let rough = roughPart()
        let plot = ReportPlot.make(
            section: rough.section, singer: rough.singer, target: rough.target, learned: nil, alignment: 0)
        #expect(plot.slips.count == plot.singer.count)
        let marked = plot.singer.indices.filter { plot.slips[$0] }
        #expect(marked.count == 28)
        #expect(marked.allSatisfy { rough.slip.contains(plot.singer[$0].time) })

        // The drawn line has nothing in the columns the slip fills, and the stretch sung 10 under is drawn 2 over.
        let count = 575
        let columns = plot.columns(count: count)
        let inSlip = (0..<count).filter { column in
            columns.start(of: column) >= rough.slip.lowerBound
                && columns.start(of: column) + columns.columnSeconds <= rough.slip.upperBound
        }
        #expect(inSlip.count >= 3)
        for column in inSlip {
            #expect(columns.singer[column].map { abs($0 - 62.67) < 1.0 } ?? true, "a slip drawn at \(columns.singer[column] ?? 0)")
        }
        let over = (0..<count).filter { column in
            columns.start(of: column) >= rough.offByATone.lowerBound && columns.start(of: column) < rough.offByATone.upperBound
        }.compactMap { columns.singer[$0] }.filter { $0 > 64 && $0 < 66 }
        #expect(!over.isEmpty)

        // The grade is the grader's own: the slip's readings are counted as the matcher counted them.
        let measure = TakeScorer.measure(rough.section, singer: rough.singer, target: rough.target)
        let inside = Int((measure.inTune * Double(measure.covered)).rounded())
        let counted = plot.singer.indices.filter { plot.counted[$0] && plot.trace.matches[$0]?.inside == true }.count
        #expect(inside > 1_000)
        #expect(counted == inside, "the plot counts \(counted), the grader counted \(inside)")
        let slipsCounted = marked.filter { plot.counted[$0] && plot.trace.matches[$0] != nil }.count
        #expect(slipsCounted == marked.count)
    }

    @Test func aTryIsPlottedAgainstTheLineItWasGradedAgainst() {
        typealias Line = ReportPlot.Line
        // Graded against the mix: the take's own line, whatever has been learned since.
        #expect(ReportPlot.line(graded: .mix, melodyLoaded: false, covers: false) == Line.own)
        #expect(ReportPlot.line(graded: .mix, melodyLoaded: true, covers: true) == Line.own)
        // Graded against the learned melody: that line once it is there, and the loading state while it is on its way,
        // as at launch, when the history shows before the melody's lookup finishes.
        #expect(ReportPlot.line(graded: .learned, melodyLoaded: false, covers: false) == Line.loading)
        #expect(ReportPlot.line(graded: .learned, melodyLoaded: true, covers: true) == Line.learned)
        // And nothing, rather than the take's own line, when the lookup is done and has no line for the part.
        #expect(ReportPlot.line(graded: .learned, melodyLoaded: true, covers: false) == Line.unavailable)
    }
}
