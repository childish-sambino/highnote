import Foundation
import Testing

@testable import HighnoteCore

@Suite struct TakeScoringTests {
    private static let section = SongSection(
        id: 0, start: 10, end: 20,
        lines: [LineWindow(start: 10, end: 13), LineWindow(start: 13.5, end: 16.5), LineWindow(start: 17, end: 20)])

    /// The song's melody, voiced from 8 s to 22 s.
    private static let target = (0...1400).map { SongPoint(song: 8 + Double($0) * 0.01, midi: testMelody(8 + Double($0) * 0.01)) }

    /// A singer at the mic's reading rate from 8 s to 22 s, with `midi` deciding each reading.
    private static func singer(_ midi: (Double) -> Double?) -> [SongPoint] {
        (0..<2625).map {
            let song = 8 + Double($0) / 187.5
            return SongPoint(song: song, midi: midi(song))
        }
    }

    private static func outcome(_ singer: [SongPoint]) -> SectionOutcome {
        TakeScorer.outcome(section, singer: singer, target: target, songStart: 8, songEnd: 22)
    }

    private static func measure(_ singer: [SongPoint]) -> SectionMeasure {
        TakeScorer.measure(section, singer: singer, target: target)
    }

    @Test func perfectSingerIsSpotOn() throws {
        guard case .graded(let grade) = Self.outcome(Self.singer { testMelody($0) }) else {
            Issue.record("expected a grade")
            return
        }
        #expect(grade.inTune >= 0.98)
        #expect(grade.level == .spotOn)
        #expect(abs(grade.medianCents) < 1)
    }

    @Test func thirtyCentsFlatIsFlatAndStillClose() throws {
        guard case .graded(let grade) = Self.outcome(Self.singer { testMelody($0) - 0.30 }) else {
            Issue.record("expected a grade")
            return
        }
        #expect(grade.inTune >= 0.98)
        #expect(grade.close >= 0.98)
        #expect(grade.medianCents > -31 && grade.medianCents < -29)
    }

    @Test func octaveDownScoresTheSame() throws {
        let perfect = Self.measure(Self.singer { testMelody($0) })
        let octave = Self.measure(Self.singer { testMelody($0) - 12 })
        #expect(octave.expected == perfect.expected)
        #expect(octave.covered == perfect.covered)
        #expect(octave.inTune == perfect.inTune)
        #expect(octave.close == perfect.close)
        #expect(abs(try #require(octave.medianCents) - (try #require(perfect.medianCents))) < 0.01)
    }

    @Test func mostlySilentSingerIsNotGraded() throws {
        let quiet = Self.singer { song in (song - 8).truncatingRemainder(dividingBy: 2) < 0.3 ? testMelody(song) : nil }
        #expect(Self.measure(quiet).covered >= TakeScorer.minimumPairs)
        guard case .couldntHear(let coverage) = Self.outcome(quiet) else {
            Issue.record("expected couldntHear")
            return
        }
        #expect((0.12...0.22).contains(coverage))
    }

    @Test func readingsOutsideLyricLinesNeverCount() throws {
        let section = Self.section
        let singer = Self.singer { song in
            section.lines.contains { $0.start <= song && song < $0.end } ? testMelody(song) : testMelody(song) + 5
        }
        let insideOnly = singer.filter { reading in section.lines.contains { $0.start <= reading.song && reading.song < $0.end } }
        let measure = Self.measure(singer)
        #expect(measure == Self.measure(insideOnly))
        #expect(abs(measure.melodySeconds - 9.0) < 0.02)
        #expect(measure.inTune >= 0.98)
    }

    @Test func aTakeThatStoppedShortOfASectionDidNotSingIt() {
        let singer = Self.singer { testMelody($0) }
        #expect(TakeScorer.outcome(Self.section, singer: singer, target: Self.target, songStart: 8, songEnd: 19) == .notSung)
        #expect(TakeScorer.outcome(Self.section, singer: singer, target: Self.target, songStart: 12, songEnd: 22) == .notSung)
        // A take lands a few hundredths past where it starts, so a small shortfall at an edge still counts.
        let nearEnough = TakeScorer.outcome(Self.section, singer: singer, target: Self.target, songStart: 10.4, songEnd: 19.6)
        #expect(nearEnough != .notSung)
    }

    @Test func aSectionWithoutMelodyIsNotGraded() {
        let silentSong = Self.target.map { SongPoint(song: $0.song, midi: nil) }
        let singer = Self.singer { testMelody($0) }
        #expect(
            TakeScorer.outcome(Self.section, singer: singer, target: silentSong, songStart: 8, songEnd: 22) == .noMelody)
    }

    @Test func practiceOrderPutsTheWeakestGradedPartsFirst() {
        func row(_ id: Int, _ outcome: SectionOutcome) -> SectionRow {
            let section = SongSection(id: id, start: Double(id) * 20, end: Double(id) * 20 + 15, lines: [])
            return SectionRow(section: section, outcome: outcome, take: nil)
        }
        func graded(_ inTune: Double) -> SectionOutcome {
            .graded(SectionGrade(inTune: inTune, close: 1, medianCents: 0, coverage: 1, pairs: 500, level: .close))
        }
        let rows = [
            row(0, .notSung), row(1, graded(0.8)), row(2, .noMelody), row(3, graded(0.4)), row(4, .couldntHear(coverage: 0.1)),
            row(5, graded(0.4)),
        ]
        #expect(TakeReport.practiceOrder(rows).map(\.id) == [3, 5, 1, 4, 2, 0])
    }

    @Test func theStoppedNoticeIsLeftToTheSummaryWhenNothingWasSung() {
        let track = TrackInfo(title: "Lantern Weather", artist: "The Placeholder Band", album: "", duration: 215, persistentID: nil)
        let sections = SongSections.fixedWindows(duration: 215)
        func report(_ outcomes: [SectionOutcome], songEnd: Double, kind: TakeKind) -> TakeReport {
            let rows = sections.enumerated().map { index, section in
                SectionRow(section: section, outcome: outcomes[index], take: nil)
            }
            return TakeReport(
                track: track, source: .fixedWindows, rows: rows, songStart: 0, songEnd: songEnd, latestKind: kind)
        }
        let unsung = Array(repeating: SectionOutcome.notSung, count: sections.count)
        let grade = SectionOutcome.graded(
            SectionGrade(inTune: 0.8, close: 1, medianCents: 0, coverage: 1, pairs: 500, level: .spotOn))
        let oneGraded = [grade] + unsung.dropFirst()

        // The first take stopped at 0:05, before any part finished. The summary says so, and the notice would repeat it.
        #expect(report(unsung, songEnd: 5, kind: .fullRun(from: 0)).nothingSung)
        #expect(report(unsung, songEnd: 5, kind: .fullRun(from: 0)).stoppedEarlyAt == nil)
        // Once a part is graded the notice says where the take stopped, for a full run only.
        #expect(report(oneGraded, songEnd: 20, kind: .fullRun(from: 0)).stoppedEarlyAt == 20)
        #expect(report(oneGraded, songEnd: 20, kind: .retry(section: 0)).stoppedEarlyAt == nil)
        #expect(report(oneGraded, songEnd: 214.5, kind: .fullRun(from: 0)).stoppedEarlyAt == nil)
    }

    @Test func pressingNextPartVisitsEveryPartBeforeWrapping() {
        let track = TrackInfo(title: "Lantern Weather", artist: "The Placeholder Band", album: "", duration: 215, persistentID: nil)
        func grade(_ inTune: Double) -> SectionOutcome {
            .graded(SectionGrade(inTune: inTune, close: 1, medianCents: 0, coverage: 1, pairs: 500, level: .close))
        }
        let outcomes: [SectionOutcome] = [
            grade(0.8), .notSung, grade(0.2), .noMelody, .couldntHear(coverage: 0.1), grade(0.5), grade(0.2), .notSung,
            grade(0.95), grade(0.4),
        ]
        let rows = outcomes.enumerated().map { index, outcome in
            SectionRow(
                section: SongSection(id: index, start: Double(index) * 20, end: Double(index) * 20 + 15, lines: []),
                outcome: outcome, take: nil)
        }
        let report = TakeReport(track: track, source: .lyrics, rows: rows, songStart: 0, songEnd: 200)
        let order = TakeReport.practiceOrder(rows).map(\.id)

        var visited = [order[0]]
        for _ in 1..<rows.count { visited.append(report.nextPart(after: visited.last!)!) }
        #expect(visited == order)
        #expect(report.nextPart(after: visited.last!) == order[0])

        let alone = TakeReport(track: track, source: .lyrics, rows: [rows[0]], songStart: 0, songEnd: 200)
        #expect(alone.nextPart(after: 0) == nil)
    }
}
