import Foundation
import Testing

@testable import HighnoteCore

@Suite struct PlotColumnsTests {
    /// Columns a plot of 500 points is drawn in, one for every two points.
    private static let columns = 250

    /// The made-up song's 10 parts, and the singing of one whole-song take in its song time: an octave under the song,
    /// 55% in tune, in stretches of 0.08 s, and otherwise three semitones high; 5% of the readings unvoiced, and 60
    /// readings that slip far off, as a pitch detector's do. Stretches that short put the singer in and out of tune
    /// within a column, which is what a column has to decide.
    private static let song: (sections: [SongSection], singer: [SongPoint], target: [SongPoint]) = {
        let entries = SyncedLyrics.parse((try? Fixture.text("made_up_song.lrc")) ?? "").entries
        let sections = SongSections.sections(from: SongSections.lineWindows(entries, duration: 215))
        var random = SeededRandom(seed: 17)
        var off = false
        var singer = (0..<Int(215 / readingStep)).map { k -> SongPoint in
            let time = Double(k) * readingStep
            if k % 15 == 0 { off = random.unit() >= 0.55 }
            guard random.unit() >= 0.05, let note = wholeSongMelody(time) else { return SongPoint(song: time, midi: nil) }
            return SongPoint(song: time, midi: note - 12 + (off ? 3 : 0.2 * sin(time * 4)))
        }
        for g in 0..<60 {
            let at = Int(random.unit() * Double(singer.count - 2))
            singer[at].midi = singer[at].midi.map { $0 + (g % 2 == 0 ? -19 : 12) }
        }
        let target = (0..<21_500).map { SongPoint(song: Double($0) * 0.01, midi: wholeSongMelody(Double($0) * 0.01)) }
        return (sections, singer, target)
    }()

    /// The parts the grader graded, with the plot of the take's try at each and its in-tune share.
    private static func gradedParts() -> [(section: SongSection, plot: ReportPlot, columns: PlotColumns, inTune: Double)] {
        song.sections.compactMap { section in
            guard case .graded(let grade) = TakeScorer.outcome(
                section, singer: song.singer, target: song.target, songStart: 0, songEnd: 215)
            else { return nil }
            let plot = ReportPlot.make(section: section, singer: song.singer, target: song.target, learned: nil, alignment: 0)
            return (section, plot, plot.columns(count: columns), grade.inTune)
        }
    }

    @Test func theMintColumnsShareMatchesTheGradersInTuneShareAndStaysInsideTheLines() {
        let parts = Self.gradedParts()
        #expect(parts.count >= 8)
        var worst = 0.0
        for part in parts {
            let mint = part.columns.mintRuns + part.columns.mintMoveRuns
            let drawn = mint.reduce(0) { $0 + $1.count }
            let matched = part.columns.matched.filter { $0 }.count
            #expect(matched > 20)
            let share = Double(drawn) / Double(matched)
            worst = max(worst, abs(share - part.inTune))
            // A column is a tenth of a second and a stretch of the singing is 0.08 s, so a column that straddles two
            // stretches goes whichever way most of its readings do, and what the columns miss on one side they gain on
            // the other. The shares agree to within a few points, not exactly.
            #expect(
                abs(share - part.inTune) < 0.06,
                "part \(part.section.id): \(Int((share * 100).rounded()))% of matched columns Mint, graded \(Int((part.inTune * 100).rounded()))%")

            // No Mint column is outside the part's lyric lines, though the singer sang through the margins and rests.
            for column in mint.flatMap({ Array($0) }) {
                let start = part.columns.start(of: column)
                let end = start + part.columns.columnSeconds
                #expect(part.section.lines.contains { $0.start < end && start < $0.end }, "part \(part.section.id) column at \(start)")
            }
        }
        print("plot columns: worst gap between Mint share and graded share \(worst) over \(parts.count) parts")
        #expect(worst > 0, "the shares are not all exactly equal")
    }

    @Test func theSingersLineJoinsNoNoteToTheNextAndSitsInTheBandsOctave() {
        var checked = 0
        var near = 0
        var runs = 0
        for part in Self.gradedParts() {
            runs += part.columns.singerRuns.count
            // No step inside a run is a jump.
            for run in part.columns.singerRuns {
                for column in run.dropFirst() {
                    guard let a = part.columns.singer[column - 1], let b = part.columns.singer[column] else { continue }
                    #expect(abs(a - b) < PitchRuns.jumpSemitones, "a jump of \(abs(a - b)) semitones inside a run")
                }
            }
            // The singer sang an octave under the song, so the folded line is drawn with the band, not 12 semitones
            // under it.
            for column in 0..<part.columns.count {
                guard let singer = part.columns.singer[column], let band = part.columns.band[column] else { continue }
                checked += 1
                if abs(singer - band) <= 6 { near += 1 }
            }
        }
        print("plot columns: \(near) of \(checked) columns with both lines within half an octave, \(runs) singer runs")
        #expect(checked > 1_000)
        #expect(Double(near) / Double(checked) > 0.99, "\(near) of \(checked) columns with both lines within half an octave")
    }

    @Test func theDrawnSingerLineSitsOnTheBandWhereMintIsDrawnAndOffItWhereItIsNot() {
        var mintColumns = 0
        var mintOff = 0
        var plainColumns = 0
        var plainInside = 0
        for part in Self.gradedParts() {
            for column in 0..<part.columns.count where part.columns.matched[column] {
                guard let singer = part.columns.singer[column], let band = part.columns.band[column] else { continue }
                let inside = abs(singer - band) <= TakeScorer.inTuneCents / 100
                if part.columns.mint[column] {
                    mintColumns += 1
                    if !inside { mintOff += 1 }
                } else {
                    plainColumns += 1
                    if inside { plainInside += 1 }
                }
            }
        }
        let mintShare = Double(mintOff) / Double(mintColumns)
        let plainShare = Double(plainInside) / Double(plainColumns)
        print("plot columns: \(mintOff) of \(mintColumns) Mint columns drawn off the band; \(plainInside) of \(plainColumns) other matched columns drawn inside it")
        #expect(mintColumns > 500 && plainColumns > 500)
        // A column's Mint goes by whether half of its readings are inside and its line is where the middle reading is,
        // so they part only where a column is close to half and half. In this fixture the singing changes between in
        // tune and off every 0.08 s and a column is a tenth of a second, so one column in 40 is about as many as that
        // gives; a line drawn from a window around the column, as it was, parted from the Mint in one in four.
        #expect(mintShare < 0.04, "\(mintOff) of \(mintColumns) Mint columns have the line off the band")
        #expect(plainShare < 0.04, "\(plainInside) of \(plainColumns) columns that aren't Mint have the line on the band")
    }

    /// A plot of 26 s whose song is held notes with vibrato, each followed by a note of a tenth of a second three
    /// semitones above it and then the held note again, then a rest and a scale of eight notes of a tenth of a second.
    /// `offset` moves it against the columns. Also the semitone of each note, in order.
    private static func shortNotes(offset: Double, columns: Int) -> (plot: PlotColumns, notes: [Int]) {
        var events: [(start: Double, end: Double, pitch: Double, vibrato: Bool)] = []
        var notes: [Int] = []
        var time = 3.0 + offset
        func note(_ pitch: Int, _ seconds: Double, vibrato: Bool) {
            events.append((time, time + seconds, Double(pitch), vibrato))
            notes.append(pitch)
            time += seconds
        }
        for held in stride(from: 55, through: 63, by: 2) {
            note(held, 1.4, vibrato: true)
            note(held + 3, 0.1, vibrato: false)
            note(held, 1.4, vibrato: true)
        }
        time += 0.3
        for step in 0..<8 { note(66 + 2 * step, 0.1, vibrato: false) }
        let section = SongSection(id: 0, start: 2, end: 26, lines: [LineWindow(start: 2, end: 26)])
        let target = (0..<2_600).map { k -> SongPoint in
            let at = 1 + Double(k) * 0.01
            guard let event = events.first(where: { $0.start <= at && at < $0.end }) else { return SongPoint(song: at, midi: nil) }
            return SongPoint(song: at, midi: event.pitch + (event.vibrato ? 0.15 * sin(2 * Double.pi * 5.5 * at) : 0))
        }
        let plot = ReportPlot.make(section: section, singer: [], target: target, learned: nil, alignment: 0)
        return (plot.columns(count: columns), notes)
    }

    @Test func aNoteOfATenthOfASecondAndEveryStepOfAScaleOfThemAreDrawnAtAnyWidth() {
        for columns in [250, 575] {
            // Each offset puts the notes in a different place against the columns' edges.
            for offset in stride(from: 0.0, to: 0.2, by: 0.011) {
                let (plot, notes) = Self.shortNotes(offset: offset, columns: columns)
                let drawn = plot.bandRuns.map { run in
                    Int((run.compactMap { plot.band[$0] }.reduce(0, +) / Double(run.count)).rounded())
                }
                #expect(
                    drawn == notes,
                    "\(columns) columns, offset \(offset): drew \(drawn.count) of \(notes.count) notes, \(drawn)")
            }
        }
    }

    @Test func theRoughPartDrawsEachNoteAsOneFlatBarAndEachSlideAsAConnector() {
        let rough = roughPart()
        let plot = ReportPlot.make(
            section: rough.section, singer: rough.singer, target: rough.target, learned: nil, alignment: 0)
        for count in [235, 575] {
            let columns = plot.columns(count: count)
            let width = (plot.to - plot.from) / Double(count)
            func column(at time: Double) -> Int { Int((time - plot.from) / width) }

            #expect(columns.bandRuns.count == 14, "\(count) columns: \(columns.bandRuns.count) bars")
            for (run, note) in zip(columns.bandRuns, rough.notes) {
                let values = run.compactMap { columns.band[$0] }
                #expect(values.count == run.count)
                #expect(Set(values).count == 1, "a bar at \(note) isn't flat: \(Set(values))")
                #expect(abs((values.first ?? 0) - note) < 0.15, "a bar at \(values.first ?? 0), expected \(note)")
            }

            // The stray fragment in the rest draws nothing.
            for time in stride(from: rough.fragment.lowerBound, through: rough.fragment.upperBound, by: 0.01) {
                #expect(columns.band[column(at: time)] == nil, "\(count) columns: song drawn at the fragment")
            }

            // The 0.3 s descent from the 58 bar to the 53 bar is one line that reaches both bars and only goes down.
            let descent = rough.moves[7]
            let middle = column(at: (descent.lowerBound + descent.upperBound) / 2)
            let connector = columns.connectors.first { $0.contains(middle) }
            #expect(connector != nil, "\(count) columns: no line through the descent")
            if let connector {
                #expect(connector.lowerBound == columns.bandRuns[6].upperBound - 1)
                #expect(connector.upperBound - 1 == columns.bandRuns[7].lowerBound)
                let values = connector.compactMap { columns.band[$0] }
                #expect(values.count == connector.count)
                #expect(zip(values, values.dropFirst()).allSatisfy { $0 >= $1 }, "the line climbs: \(values)")
            }
        }
    }

    @Test func theMoveLinesAreMintExactlyWhereTheSingerWasInsideAsTheySlide() {
        let rough = roughPart()
        let plot = ReportPlot.make(
            section: rough.section, singer: rough.singer, target: rough.target, learned: nil, alignment: 0)
        for count in [235, 575] {
            let columns = plot.columns(count: count)
            let drawn = Set(columns.mintMoveRuns.flatMap { Array($0) })
            let noteColumns = Set(columns.bandRuns.flatMap { Array($0) })
            let lineColumns = Set(columns.connectors.flatMap { Array($0) })
            let expected = Set(
                (0..<count).filter {
                    columns.mint[$0] && columns.band[$0] != nil && !noteColumns.contains($0) && lineColumns.contains($0)
                })
            #expect(drawn.count >= 3, "\(count) columns: \(drawn.count) Mint columns on the lines")
            #expect(drawn == expected, "\(count) columns: the Mint on the lines isn't the columns the singer was inside in")
        }
    }

    /// A held note with vibrato of 0.15 semitone either way at 5.5 Hz, then a note two semitones up, in a part of 6 s.
    private static func heldNotes() -> PlotColumns {
        let section = SongSection(id: 0, start: 2, end: 8, lines: [LineWindow(start: 2, end: 8)])
        let target = (0..<1_000).map { k -> SongPoint in
            let time = 1 + Double(k) * 0.01
            guard time >= 2, time < 8 else { return SongPoint(song: time, midi: nil) }
            return SongPoint(song: time, midi: (time < 5 ? 60 : 62) + 0.15 * sin(2 * Double.pi * 5.5 * time))
        }
        // Columns of about a tenth of a second: 8 s of plot in 90 columns.
        return ReportPlot.make(section: section, singer: [], target: target, learned: nil, alignment: 0).columns(count: 90)
    }

    @Test func aHeldNoteWithVibratoIsOneFlatRunAndANoteChangeBreaksTheBand() {
        let columns = Self.heldNotes()
        #expect(columns.bandRuns.count == 2, "\(columns.bandRuns) is a run for each note")
        let swing = 0.3
        for run in columns.bandRuns {
            let values = run.compactMap { columns.band[$0] }
            #expect(values.count > 25)
            let steps = zip(values, values.dropFirst()).map { abs($0 - $1) }
            // The vibrato swings a third of a semitone and its cycle is two columns, so columns of half a cycle would
            // alternate by the whole swing. Columns that see a whole cycle step by a fraction of it.
            print("plot columns: largest step between columns of a held vibrato note \(steps.max() ?? 0) semitones, swing \(swing)")
            #expect((steps.max() ?? 0) < swing / 3, "largest step \(steps.max() ?? 0), swing \(swing)")
        }
        // The note change is two flat pieces: the first ends on the first note and the second starts on the second.
        let first = columns.bandRuns[0]
        let second = columns.bandRuns[1]
        #expect(first.upperBound == second.lowerBound)
        #expect(abs((columns.band[first.upperBound - 1] ?? 0) - 60) < 0.2)
        #expect(abs((columns.band[second.lowerBound] ?? 0) - 62) < 0.2)
    }

    @Test func aSlideStaysOneSingerRunANoteChangeBreaksItAndALoneReadingStillShows() {
        // The song holds one pitch the whole part, so the singer's octave stays where it is sung.
        let section = SongSection(id: 0, start: 2, end: 12, lines: [LineWindow(start: 2, end: 12)])
        let target = (0..<1_400).map { SongPoint(song: Double($0) * 0.01, midi: 61.5) }
        let columns = 100
        let width = 12.0 / Double(columns)
        // Column 20 is where a held note starts and slides up three semitones over a second, ends 0.5 s later, and
        // gives way to a note three semitones higher. Column 70 has 30 ms of singing and nothing around it.
        let singer = (0..<Int(10 / readingStep)).map { k -> SongPoint in
            let time = 1 + Double(k) * readingStep
            let slide = time - (1 + 20 * width)
            let pitch: Double?
            switch time {
            case ..<(1 + 20 * width): pitch = nil
            case ..<(1 + 20 * width + 1.5): pitch = 60 + 3 * min(max(slide, 0), 1)
            case ..<(1 + 20 * width + 2.0): pitch = 66
            case ..<(1 + 70 * width + 0.02): pitch = nil
            case ..<(1 + 70 * width + 0.05): pitch = 60
            default: pitch = nil
            }
            return SongPoint(song: time, midi: pitch)
        }
        let plot = ReportPlot.make(section: section, singer: singer, target: target, learned: nil, alignment: 0)
            .columns(count: columns)
        let runs = plot.singerRuns
        #expect(runs.count == 3, "\(runs)")
        guard runs.count == 3 else { return }
        // The slide is steps of a third of a semitone from one column to the next and is one run to its end.
        #expect(runs[0].lowerBound == 20 && runs[0].count > 10)
        // The note three semitones higher starts its own run on the column after the slide's last.
        #expect(runs[1].lowerBound == runs[0].upperBound && abs((plot.singer[runs[1].lowerBound] ?? 0) - 66) < 0.01)
        #expect(runs[2] == 70..<71, "a reading with nothing around it is a run of its own column")
    }

    /// 24 s of a held note on 60, sung with a vibrato of `amplitude` semitones either way at 5.5 Hz, against a band
    /// held flat at the same note, in a part that the plot gives a second of margin on each side.
    private static func vibratoColumns(amplitude: Double, columns: Int) -> PlotColumns {
        let section = SongSection(id: 0, start: 2, end: 26, lines: [LineWindow(start: 2, end: 26)])
        let target = (0..<2_800).map { SongPoint(song: Double($0) * 0.01, midi: 60) }
        let singer = (0..<Int(24 / readingStep)).map { k -> SongPoint in
            let time = 2 + Double(k) * readingStep
            return SongPoint(song: time, midi: 60 + amplitude * sin(2 * Double.pi * 5.5 * time))
        }
        return ReportPlot.make(section: section, singer: singer, target: target, learned: nil, alignment: 0)
            .columns(count: columns)
    }

    @Test func aHeldNoteWithAnyVibratoOfASingerIsOneSingerRunAtAnyWidth() {
        for amplitude in [0.5, 0.7, 0.8, 1.0] {
            for columns in [250, 400] {
                let plot = Self.vibratoColumns(amplitude: amplitude, columns: columns)
                #expect(
                    plot.singerRuns.count == 1,
                    "vibrato of \(amplitude) over \(columns) columns drew \(plot.singerRuns.count) runs")
            }
        }
    }

    @Test func aSingleReadingSlipOfThePitchDetectorDrawsNoColumnOffTheNote() {
        // Four held notes of 6 s on C, D, E, and F, and a reading in 100 of the song's line slipped 5 semitones off, as
        // the song's line does when the detector is unsure. Columns of 0.065 s hold 6 or 7 readings, so a slip is a
        // minority of its column and the held note wins it.
        let notes = [60.0, 62, 64, 65]
        var random = SeededRandom(seed: 29)
        let target = (0..<2_800).map { k -> SongPoint in
            let time = Double(k) * 0.01
            guard time >= 2, time < 26 else { return SongPoint(song: time, midi: nil) }
            let note = notes[Int((time - 2) / 6)]
            return SongPoint(song: time, midi: note + (random.unit() < 0.01 ? 5 : 0))
        }
        let section = SongSection(id: 0, start: 2, end: 26, lines: [LineWindow(start: 2, end: 26)])
        for columns in [250, 400] {
            let plot = ReportPlot.make(section: section, singer: [], target: target, learned: nil, alignment: 0)
                .columns(count: columns)
            let drawn = plot.band.compactMap { $0 }
            #expect(drawn.count > columns * 8 / 10)
            let off = drawn.filter { value in notes.allSatisfy { abs(value - $0) > 0.3 } }
            #expect(off.isEmpty, "\(columns) columns: \(off.count) of \(drawn.count) columns are off the note, \(off.prefix(5))")
        }
    }

    @Test func aNoteTooShortToSayWhereItGoesStillBreaksTheSingersLine() {
        // Twelve notes of a quarter second, each two semitones above the one before, sung without a rest between them
        // and in tune with the song, in columns of a tenth of a second: a note is two or three columns, so a column
        // that steps to a new note has little after it to show whether the line comes back.
        let section = SongSection(id: 0, start: 2, end: 5, lines: [LineWindow(start: 2, end: 5)])
        func note(_ time: Double) -> Double? { time >= 2 && time < 5 ? 50 + 2 * Double(Int((time - 2) / 0.25)) : nil }
        let target = (0..<700).map { SongPoint(song: Double($0) * 0.01, midi: note(Double($0) * 0.01)) }
        let singer = (0..<Int(6 / readingStep)).map { SongPoint(song: Double($0) * readingStep, midi: note(Double($0) * readingStep)) }
        let plot = ReportPlot.make(section: section, singer: singer, target: target, learned: nil, alignment: 0)
            .columns(count: 50)
        #expect(plot.singerRuns.count == 12, "\(plot.singerRuns)")
        #expect(plot.singerRuns.allSatisfy { $0.count <= 3 })
    }
}
