import Foundation
import Testing

@testable import HighnoteCore

@Suite struct AnnouncementsTests {
    private static func change(
        _ from: (ScreenKind, TakePhase), _ to: (ScreenKind, TakePhase), _ purpose: RunPurpose?, label: String? = nil,
        problem: TakeProblem? = nil
    ) -> ScreenChange {
        ScreenChange(
            from: ScreenStage(kind: from.0, phase: from.1), to: ScreenStage(kind: to.0, phase: to.1), purpose: purpose,
            practiceLabel: label, problem: problem)
    }

    @Test func saysWhatStartedAndEnded() {
        let full = RunPurpose.take(.fullRun(from: 0))
        let listen = RunPurpose.listen(SongSpan(0, 215))

        // A take starts running once Music is ready, a practice names its part, and a listen says the mic is off.
        #expect(Announcements.text(for: Self.change((.idle, .preparing), (.take, .running), full)) == "Listening. Sing along.")
        let practice = Self.change((.report, .preparing), (.take, .running), .take(.retry(section: 3)), label: "The tram goes by…")
        #expect(Announcements.text(for: practice) == "Listening. Practicing \u{201C}The tram goes by…\u{201D}.")
        #expect(
            Announcements.text(for: Self.change((.learning, .preparing), (.learning, .running), listen))
                == "Learning this song. Your microphone is off.")

        // A take stopped, and a listen stopped.
        #expect(Announcements.text(for: Self.change((.take, .running), (.take, .finishing), full)) == "Stopped. Grading your take.")
        #expect(Announcements.text(for: Self.change((.learning, .running), (.learning, .finishing), listen)) == "Wrapping up.")

        // A take that stops before it runs because of a problem says nothing, since the notice shows the problem. Nor
        // do the changes that only get the screen ready, finish it, or change the screen under the same phase.
        #expect(Announcements.text(for: Self.change((.idle, .preparing), (.idle, .idle), nil)) == nil)
        #expect(Announcements.text(for: Self.change((.take, .running), (.report, .idle), nil)) == nil)
        #expect(Announcements.text(for: Self.change((.take, .finishing), (.report, .idle), nil)) == nil)
        #expect(Announcements.text(for: Self.change((.idle, .idle), (.idle, .waitingForPermission), nil)) == nil)
        #expect(Announcements.text(for: Self.change((.idle, .waitingForPermission), (.idle, .preparing), full)) == nil)
        #expect(Announcements.text(for: Self.change((.take, .running), (.take, .running), full)) == nil)
        #expect(Announcements.text(for: Self.change((.idle, .idle), (.report, .idle), nil)) == nil)
    }

    @Test func aProblemThatStopsARunIsSpokenOnceAndNotAsAGradedStop() {
        let full = RunPurpose.take(.fullRun(from: 0))
        let listen = RunPurpose.listen(SongSpan(0, 215))
        // A run the tap hears nothing in stops three seconds after it began, with the problem already set. The stop
        // isn't "Stopped. Grading your take." and the problem is said once, in the notice's words.
        for problem in [TakeProblem.noMusicAudio, .couldNotSync, .vocalModelNotReady, .outputChanged] {
            #expect(Announcements.text(for: Self.change((.take, .running), (.take, .finishing), full, problem: problem)) == nil)
            #expect(Announcements.text(for: Self.change((.learning, .running), (.learning, .finishing), listen, problem: problem)) == nil)
            #expect(Announcements.problem(problem) == ReportCopy.message(for: problem))
        }
        #expect(Announcements.text(for: Self.change((.take, .running), (.take, .finishing), full)) == "Stopped. Grading your take.")
        #expect(Announcements.problem(nil) == nil)
    }

    private static let song = TrackInfo(
        title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 215,
        persistentID: "FIXTURE-LANTERN")

    private static func grade(_ share: Double) -> SectionGrade {
        SectionGrade(inTune: share, close: share, medianCents: 0, coverage: 0.8, pairs: 100, level: .workOnIt)
    }

    /// A report of 10 parts with the given outcomes, each produced by `take`, the rest not sung.
    private static func report(_ outcomes: [Int: SectionOutcome], latest: TakeKind, take: UUID? = nil) -> TakeReport {
        let rows = (0..<10).map { index -> SectionRow in
            let start = Double(index) * 20
            let end = start + 15
            let section = SongSection(id: index, start: start, end: end, lines: [LineWindow(start: start, end: end)])
            let sungIn: UUID? = outcomes[index] == nil ? nil : take
            return SectionRow(section: section, outcome: outcomes[index] ?? .notSung, take: sungIn)
        }
        return TakeReport(track: song, source: .lyrics, rows: rows, songStart: 0, songEnd: 200, latestKind: latest)
    }

    @Test func aResultIsSpokenOnceForTheTakeThisSessionRecorded() {
        let take = UUID()
        let recorded = (take: take, song: Self.song.storageID)

        // A full run says the report's summary.
        let run = Self.report(
            [0: .graded(Self.grade(0.74)), 1: .graded(Self.grade(0.41))], latest: .fullRun(from: 0), take: take)
        let said = Announcements.result(newest: take, recorded: recorded, spoken: nil, report: run, comparison: nil)
        #expect(said?.take == take && said?.text == ReportCopy.summary(run))

        // A practice with an earlier like try says its banner, and with none says the part's own result.
        let practice = Self.report([3: .graded(Self.grade(0.204))], latest: .retry(section: 3), take: take)
        let comparison = SectionComparison(
            section: 3, latest: .graded(Self.grade(0.204)), latestTake: take, previous: Self.grade(0.035), previousTake: UUID(),
            changePoints: 16.9)
        #expect(
            Announcements.result(newest: take, recorded: recorded, spoken: nil, report: practice, comparison: comparison)?.text
                == "Better! 20% in tune, up 16 points from 4%.")
        let first = Announcements.result(newest: take, recorded: recorded, spoken: nil, report: practice, comparison: nil)
        #expect(first?.text == "Let's work on this one. 20% in tune.")
        let unheard = Self.report([3: .couldntHear(coverage: 0.1)], latest: .retry(section: 3), take: take)
        #expect(
            Announcements.result(newest: take, recorded: recorded, spoken: nil, report: unheard, comparison: nil)?.text
                == ReportCopy.text(for: .couldntHear(coverage: 0.1)))
        // A banner of an earlier take isn't this take's.
        let stale = SectionComparison(
            section: 3, latest: .graded(Self.grade(0.5)), latestTake: UUID(), previous: Self.grade(0.1), previousTake: nil,
            changePoints: 40)
        #expect(
            Announcements.result(newest: take, recorded: recorded, spoken: nil, report: practice, comparison: stale)?.text
                == "Let's work on this one. 20% in tune.")

        // A practice that stopped before its part ended is still the newest take, but the part's row is an earlier
        // take's grade, which isn't this try's result.
        let earlier = Self.report([3: .graded(Self.grade(0.99))], latest: .retry(section: 3), take: UUID())
        #expect(
            Announcements.result(newest: take, recorded: recorded, spoken: nil, report: earlier, comparison: nil)?.text
                == ReportCopy.retryNotGraded)

        // Nothing for a take that isn't the one just recorded (opening a song's history), one already spoken, or a
        // report of another song.
        #expect(Announcements.result(newest: take, recorded: nil, spoken: nil, report: run, comparison: nil) == nil)
        #expect(Announcements.result(newest: UUID(), recorded: recorded, spoken: nil, report: run, comparison: nil) == nil)
        #expect(Announcements.result(newest: take, recorded: recorded, spoken: take, report: run, comparison: nil) == nil)
        #expect(Announcements.result(newest: take, recorded: (take: take, song: "OTHER"), spoken: nil, report: run, comparison: nil) == nil)
        #expect(Announcements.result(newest: nil, recorded: recorded, spoken: nil, report: run, comparison: nil) == nil)
    }
}
