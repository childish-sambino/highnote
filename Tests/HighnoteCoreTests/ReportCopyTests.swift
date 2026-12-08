import Foundation
import Testing

@testable import HighnoteCore

@Suite struct ReportCopyTests {
    private static let problems: [TakeProblem] = [
        .musicNotRunning, .controlDenied, .noSong, .musicFailed(-1728), .noMusicAudio, .couldNotSync,
        .micUnavailable("The device is busy."), .modelNotReady("Run the converter."), .outputChanged,
        .differentSong("Lantern Weather"), .vocalModelNotReady,
    ]

    private static let vocalModels: [VocalModelStatus] = [
        .missing, .downloading(received: 0), .downloading(received: 143_607_412), .installing, .ready,
        .failed(.network), .failed(.checksum), .failed(.install(-1)), .failed(.load(-2)),
    ]

    private static let numbers: [Double] = [0, 0.5, 1, .nan, .infinity, -.infinity]

    /// Median offsets on each side of every band of `leanSentence`, in both signs.
    private static let medians: [Double] = [0, 19.9, 20, 59.9, 60, 149.9, 150, 249.9, 250, 600, .nan, .infinity]

    private static func grade(_ share: Double, median: Double = 0, coverage: Double? = nil) -> SectionGrade {
        SectionGrade(
            inTune: share, close: share, medianCents: median, coverage: coverage ?? share, pairs: 100, level: .workOnIt)
    }

    private static let track = TrackInfo(
        title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 215,
        persistentID: "FIXTURE-LANTERN")

    /// The made-up song's 10 parts and the lyrics they were cut from.
    private static func lantern() throws -> (entries: [LyricEntry], sections: [SongSection]) {
        let entries = SyncedLyrics.parse(try Fixture.text("made_up_song.lrc")).entries
        return (entries, SongSections.sections(from: SongSections.lineWindows(entries, duration: 215)))
    }

    /// A report of the made-up song with the given outcomes by part, the rest not sung.
    private static func report(
        _ outcomes: [Int: SectionOutcome], latest: TakeKind = .fullRun(from: 0), songEnd: Double = 125
    ) throws -> TakeReport {
        let (entries, sections) = try lantern()
        let rows = sections.map { SectionRow(section: $0, outcome: outcomes[$0.id] ?? .notSung, take: nil) }
        return TakeReport(
            track: track, source: .lyrics, rows: rows, songStart: 0, songEnd: songEnd, lyricEntries: entries,
            latestKind: latest)
    }

    private static func comparison(_ latest: Double, previous: Double?) -> SectionComparison {
        SectionComparison(
            section: 3, latest: .graded(grade(latest)), latestTake: UUID(), previous: previous.map { grade($0) },
            previousTake: previous == nil ? nil : UUID(), changePoints: previous.map { (latest - $0) * 100 })
    }

    private static func attempt(_ outcome: SectionOutcome, melody: MelodySource, minute: Int) -> SectionAttempt {
        SectionAttempt(
            take: TakeSummary(
                id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60), kind: .retry(section: 3),
                songStart: 73, songEnd: 101, results: []),
            outcome: outcome, melody: melody)
    }

    /// Every public `ReportCopy` sentence over the values the app can hand it: each problem, vocal model state, level,
    /// outcome, and access, and 0, 0.5, 1, NaN, and infinity wherever a function takes a number, plus the summary for
    /// reports of every kind, the lean sentence at every size, the banner, the trend, and the part labels.
    private static func sentences() throws -> [String] {
        var text: [String] = []
        text += problems.map(ReportCopy.message(for:))
        text += problems.compactMap { Announcements.problem($0) }
        text += vocalModels.map(ReportCopy.vocalModel)
        text += [GradeLevel.spotOn, .close, .gettingThere, .workOnIt].map(ReportCopy.levelWord)
        text += [MusicAccess?.none, .allowed, .notAsked, .denied, .musicNotRunning].map(ReportCopy.noSongText)
        for number in numbers {
            let outcomes: [SectionOutcome] = [.graded(grade(number)), .couldntHear(coverage: number), .noMelody, .notSung]
            text += outcomes.map(ReportCopy.partResult)
            text += outcomes.map(ReportCopy.text(for:))
            text += outcomes.compactMap(ReportCopy.rowNumber)
            text += outcomes.map(ReportCopy.tableInTune)
            text += outcomes.map(ReportCopy.tableHeard)
            text += outcomes.map(ReportCopy.plotValue)
            text.append(ReportCopy.rowHeard(grade(number)))
            text.append(ReportCopy.inTune(grade(number)))
            text.append(ReportCopy.heard(number))
            text.append("\(ReportCopy.percent(number))")
            text.append(ReportCopy.stoppedNotice(at: number))
            text.append(ReportCopy.stoppedBeforeAPart(at: number))
            text.append(ReportCopy.finishLearning(secondsLeft: number))
            text.append(ReportCopy.runClock(heard: number, total: number))
            let part = SongSection(id: 0, start: 76, end: 100, lines: [])
            text.append(ReportCopy.practiceClock(heard: number, section: part))
            text.append(ReportCopy.lastTake(title: "Lantern Weather", start: number, end: number))
            text.append(ReportCopy.extraDelayValue(number))
            text.append(ReportCopy.reportedDelay(device: "Placeholder Headphones", seconds: number))
            text.append(ReportCopy.listenCount(ListenProgress(heard: number, total: number, finishing: false)))
            for fromTake in [true, false] {
                text.append(
                    ReportCopy.learning(LearningProgress(storageID: "X", fraction: number, fromTake: fromTake, pending: [])))
            }
            for latest in outcomes {
                let comparison = SectionComparison(
                    section: 0, latest: latest, latestTake: UUID(), previous: grade(0.5), previousTake: UUID(),
                    changePoints: number)
                text += [ReportCopy.banner(comparison)].compactMap { $0 }
                text += [ReportCopy.banner(SectionComparison(section: 0, latest: latest, latestTake: UUID()))].compactMap { $0 }
            }
            let attempts = outcomes.map { attempt($0, melody: .learned, minute: 1) }
            text += [ReportCopy.trend(attempts + attempts)].compactMap { $0 }
        }
        for median in medians {
            text += [ReportCopy.leanSentence(grade(0.5, median: median)), ReportCopy.leanSentence(grade(0.5, median: -median))]
                .compactMap { $0 }
        }
        text.append(ReportCopy.listenCount(nil))
        text += [TakeKind.fullRun(from: 0), .retry(section: 3)].map(ReportCopy.takeKind)
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        text.append(ReportCopy.takeTime(today, now: today))
        text.append(ReportCopy.takeTime(today, now: today.addingTimeInterval(3 * 86_400)))
        for kind in [TakeKind.fullRun(from: 0), .retry(section: 3)] {
            text.append(ReportCopy.plotCaption(kind: kind, date: today, now: today))
            text.append(ReportCopy.plotCaption(kind: kind, date: today, now: today.addingTimeInterval(3 * 86_400)))
        }

        // The summary and the labels, over reports of every kind and a song with and without synced lyrics.
        let (entries, sections) = try lantern()
        let outcomeSets: [[Int: SectionOutcome]] = [
            [:], [0: .couldntHear(coverage: 0.1)], [0: .noMelody, 1: .noMelody], [0: .graded(grade(0.74))],
            [0: .graded(grade(0.74)), 1: .graded(grade(0.2)), 2: .couldntHear(coverage: 0.1), 3: .graded(grade(0.5))],
            [0: .graded(grade(0.25)), 1: .graded(grade(0.1))], [0: .graded(grade(.nan)), 1: .graded(grade(.infinity))],
            Dictionary(uniqueKeysWithValues: sections.map { ($0.id, SectionOutcome.graded(grade(0.5))) }),
        ]
        for outcomes in outcomeSets {
            for kind in [TakeKind.fullRun(from: 0), .retry(section: 3)] {
                let report = try report(outcomes, latest: kind)
                text.append(ReportCopy.summary(report))
            }
        }
        for section in sections {
            let label = PartLabel.text(for: section, entries: entries, source: .lyrics)
            text += [label, PartLabel.axisLabel(label), PartLabel.start(for: section)]
            text += PartLabel.lines(for: section, entries: entries).map { PartLabel.axisLabel($0.text) }
        }
        for section in SongSections.fixedWindows(duration: 180) {
            text += [PartLabel.text(for: section, entries: [], source: .fixedWindows), PartLabel.start(for: section)]
        }

        text += [
            ReportCopy.fixedWindowsNotice, ReportCopy.nothingGraded, ReportCopy.noMelodyToGrade, ReportCopy.retryNotGraded,
            ReportCopy.notSaved, ReportCopy.practiceThisPart, ReportCopy.tryItAgain, ReportCopy.nextPart,
            ReportCopy.switchBack(to: "Lantern Weather"), ReportCopy.learningTitle, ReportCopy.finishingTitle,
            ReportCopy.learningBody, ReportCopy.finishingBody, ReportCopy.singNowInstead,
            ReportCopy.singNowInsteadNote,
            ReportCopy.firstBatchCaption, ReportCopy.stripStart, ReportCopy.stripEnd(duration: 215),
            ReportCopy.muteHint, ReportCopy.wrappingUp, ReportCopy.checkingCleanMelody, ReportCopy.gradedAgainstMix,
            ReportCopy.gradedOnTheClock, ReportCopy.allSet, ReportCopy.startTake, ReportCopy.stop,
            ReportCopy.waitingForPermission, ReportCopy.gettingMusicReady, ReportCopy.gradingYourTake,
            ReportCopy.idleInstruction, ReportCopy.orPressSpace, ReportCopy.listeningChip, ReportCopy.micOffChip,
            ReportCopy.startTakeNeedsModel, ReportCopy.startTakeListening, ReportCopy.micOffStatus,
            ReportCopy.listeningSinceLaunch, ReportCopy.timingButton, ReportCopy.silenceWarning,
            ReportCopy.speakers("Placeholder Speakers"), ReportCopy.timingTitle, ReportCopy.extraDelay,
            ReportCopy.timingReset, ReportCopy.timingHelp, ReportCopy.finishLearningItem, ReportCopy.biggerLyrics,
            ReportCopy.smallerLyrics, ReportCopy.defaultLyricSize, ReportCopy.laneLabel, ReportCopy.laneOnMelody,
            ReportCopy.laneAbove, ReportCopy.laneBelow, ReportCopy.laneNoMelody, ReportCopy.laneNotHearing,
            ReportCopy.practicing("The tram goes by with nobody…"), ReportCopy.notSungHeading, ReportCopy.notSungDetail,
            ReportCopy.inTuneHeading, ReportCopy.heardYouHeading, ReportCopy.whenHeading, ReportCopy.takeHeading,
            ReportCopy.legendSong, ReportCopy.legendYou, ReportCopy.legendInTune, ReportCopy.loadingTry,
            ReportCopy.plotUnavailable, ReportCopy.plotLabel, ReportCopy.plotContinuesBelow, ReportCopy.announceListening,
            ReportCopy.announceLearning,
            ReportCopy.announceStopped, ReportCopy.announceWrappingUp,
            ReportCopy.announcePracticing("The tram goes by with nobody…"),
        ]
        text += [-24.0, -12, 12, 24].compactMap(ReportCopy.octaveNote(shift:))
        return text
    }

    @Test func nothingASingerReadsHasJargonOrTemplateMarks() throws {
        let sentences = try Self.sentences()
        #expect(sentences.count > 300)
        for sentence in sentences {
            let lowered = sentence.lowercased()
            for banned in ["cent", "nan", "inf", "·", "→"] {
                #expect(!lowered.contains(banned), "\"\(sentence)\" contains \"\(banned)\"")
            }
        }
    }

    @Test func idleAndStatusStringsUseTitleCaseForControls() {
        #expect(ReportCopy.message(for: .noSong) == "Pick a song in Music, then press Start Take.")
        #expect(ReportCopy.finishLearning(secondsLeft: 160) == "Finish Learning (2:40 left)")
        #expect(ReportCopy.runClock(heard: 72, total: 215) == "1:12 of 3:35")
        #expect(ReportCopy.extraDelayValue(20) == "+20 ms")
        #expect(ReportCopy.extraDelayValue(-20) == "\u{2212}20 ms")
        #expect(ReportCopy.extraDelayValue(0) == "0 ms")
        #expect(ReportCopy.listenCount(ListenProgress(heard: 54, total: 177, finishing: false)) == "2:03 left")
    }

    @Test func practiceClockCountsInThenCountsThePart() {
        let part = SongSection(id: 3, start: 76, end: 100, lines: [LineWindow(start: 76, end: 100)])
        #expect(ReportCopy.practiceClock(heard: 73.8, section: part) == "Starts in 3")
        #expect(ReportCopy.practiceClock(heard: 75.9, section: part) == "Starts in 1")
        #expect(ReportCopy.practiceClock(heard: 76, section: part) == "0:00 of 0:24")
        #expect(ReportCopy.practiceClock(heard: 88.4, section: part) == "0:12 of 0:24")
        #expect(ReportCopy.practiceClock(heard: 101, section: part) == "0:24 of 0:24")
        #expect(ReportCopy.practicing("The tram goes by with nobody…") == "Practicing \u{201C}The tram goes by with nobody…\u{201D}")
    }

    @Test func summaryOnlyPraisesARealRun() throws {
        let label = "\u{201C}Paper boats are sailing down the…\u{201D}"
        let next = "The list starts with the part to practice next."
        let run: [Int: SectionOutcome] = [
            0: .graded(Self.grade(0.74)), 1: .graded(Self.grade(0.41)), 2: .couldntHear(coverage: 0.1),
            3: .graded(Self.grade(0.035)), 4: .graded(Self.grade(0.55)),
        ]
        #expect(
            ReportCopy.summary(try Self.report(run))
                == "Nice run! \(label) went best, at 74% in tune. \(next)")

        // A weak best part gets no praise and no claim that it went best.
        let weak: [Int: SectionOutcome] = [0: .graded(Self.grade(0.25)), 1: .graded(Self.grade(0.1)), 2: .graded(Self.grade(0.04))]
        let weakSummary = ReportCopy.summary(try Self.report(weak))
        #expect(weakSummary == "Thanks for singing! \(next)")
        #expect(!weakSummary.contains("Nice run") && !weakSummary.contains("went best"))

        // One graded part is named plainly, even when it went well.
        #expect(
            ReportCopy.summary(try Self.report([0: .graded(Self.grade(0.74))]))
                == "Thanks for singing! Highnote graded one part, \(label), at 74% in tune.")

        // A practice take is not a run to praise: four parts have been sung, one of them not graded.
        let practiced = ReportCopy.summary(try Self.report(run.filter { $0.key != 4 }, latest: .retry(section: 3)))
        #expect(practiced == "You've sung 4 of 10 parts so far. \(next)")
        let every = Dictionary(uniqueKeysWithValues: (0..<10).map { ($0, SectionOutcome.graded(Self.grade(0.6))) })
        #expect(ReportCopy.summary(try Self.report(every, latest: .retry(section: 7))) == "You've sung every part. \(next)")

        // With nothing graded, what happened instead.
        #expect(ReportCopy.summary(try Self.report([0: .couldntHear(coverage: 0.1)])) == ReportCopy.nothingGraded)
        #expect(ReportCopy.summary(try Self.report([0: .noMelody])) == ReportCopy.noMelodyToGrade)
        #expect(ReportCopy.summary(try Self.report([:], songEnd: 12)) == ReportCopy.stoppedBeforeAPart(at: 12))
    }

    @Test func bannerUsesTheNumbersItShows() {
        // 20.4% and 3.5% show as 20 and 4, which is 16 points, where the unrounded change says 17.
        let better = Self.comparison(0.204, previous: 0.035)
        #expect(better.changePoints.map { Int($0.rounded()) } == 17)
        #expect(ReportCopy.banner(better) == "Better! 20% in tune, up 16 points from 4%.")
        #expect(ReportCopy.bannerChange(better) == 16)
        #expect(ReportCopy.improved(better))

        // 19.5% and 17% show as 20 and 17: three points is better, though the unrounded change is 2.5.
        let edge = Self.comparison(0.195, previous: 0.17)
        #expect(ReportCopy.percent(0.195) == 20 && ReportCopy.percent(0.17) == 17)
        #expect(ReportCopy.banner(edge)?.hasPrefix("Better! 20% in tune, up 3 points from 17%.") == true)

        // 21.4% and 18.6% show as 21 and 19, two points, which is about the same, though the unrounded change is 2.8.
        let same = Self.comparison(0.214, previous: 0.186)
        #expect(ReportCopy.banner(same) == "About the same as last time: 21% in tune.")
        #expect(!ReportCopy.improved(same))

        let lower = Self.comparison(0.10, previous: 0.30)
        #expect(ReportCopy.banner(lower) == "10% in tune this time, 20 points under your last try. Give it another go.")

        // No banner without a try before it to compare to.
        #expect(ReportCopy.banner(Self.comparison(0.2, previous: nil)) == nil)
        #expect(ReportCopy.bannerChange(Self.comparison(0.2, previous: nil)) == nil)
    }

    @Test func leanSentenceIsSizedToTheAmount() {
        func sentence(_ median: Double) -> String? { ReportCopy.leanSentence(Self.grade(0.5, median: median)) }
        for sign in [1.0, -1.0] {
            let side = sign < 0 ? "low" : "high"
            let aim = sign < 0 ? "higher" : "lower"
            #expect(sentence(sign * 19.9) == nil)
            #expect(sentence(sign * 20) == "Your notes sat a little \(side), so aim a touch \(aim).")
            #expect(sentence(sign * 59.9) == "Your notes sat a little \(side), so aim a touch \(aim).")
            #expect(sentence(sign * 60) == "Your notes sat about a half step \(side), so aim a little \(aim).")
            #expect(sentence(sign * 149.9) == "Your notes sat about a half step \(side), so aim a little \(aim).")
            #expect(sentence(sign * 150) == "Your notes sat about a whole step \(side), so aim \(aim).")
            #expect(sentence(sign * 249.9) == "Your notes sat about a whole step \(side), so aim \(aim).")
            #expect(sentence(sign * 250) == "Your notes sat more than a whole step \(side), so aim \(aim).")
            #expect(sentence(sign * 600) == "Your notes sat more than a whole step \(side), so aim \(aim).")
        }
        #expect(sentence(0) == nil)
    }

    @Test func trendComparesLikeWithLike() {
        func graded(_ share: Double, _ melody: MelodySource, _ minute: Int) -> SectionAttempt {
            Self.attempt(.graded(Self.grade(share)), melody: melody, minute: minute)
        }
        // Newest first: five learned tries that count, a try Highnote couldn't hear, two graded against the mix, and a
        // sixth learned try that is too old to list.
        let attempts = [
            graded(0.23, .learned, 9), graded(0.19, .learned, 8), Self.attempt(.couldntHear(coverage: 0.1), melody: .learned, minute: 7),
            graded(0.20, .learned, 6), graded(0.50, .mix, 5), graded(0.12, .learned, 4), graded(0.60, .mix, 3),
            graded(0.04, .learned, 2), graded(0.44, .learned, 1),
        ]
        #expect(ReportCopy.trend(attempts) == "Tries so far: 4%, 12%, 20%, 19%, 23% in tune")

        // The newest graded try was against the mix, so only those are compared.
        #expect(ReportCopy.trend([graded(0.55, .mix, 10)] + attempts) == "Tries so far: 60%, 50%, 55% in tune")

        // Fewer than two like tries say nothing, however many there are of the other kind.
        #expect(ReportCopy.trend([graded(0.55, .mix, 4), graded(0.2, .learned, 3), graded(0.3, .learned, 2)]) == nil)
        #expect(ReportCopy.trend([Self.attempt(.couldntHear(coverage: 0.1), melody: .learned, minute: 1)]) == nil)
        #expect(ReportCopy.trend([]) == nil)
    }

    @Test func partRowsAndTableCellsLeadWithTheNumber() {
        let graded = Self.grade(0.204, coverage: 0.614)
        #expect(ReportCopy.rowNumber(.graded(graded)) == "20% in tune")
        #expect(ReportCopy.rowHeard(graded) == "Heard you 61%")
        #expect(ReportCopy.rowNumber(.couldntHear(coverage: 0.12)) == "Couldn't hear you well here")
        #expect(ReportCopy.rowNumber(.noMelody) == "No melody to grade")
        #expect(ReportCopy.rowNumber(.notSung) == nil)

        #expect(ReportCopy.tableInTune(.graded(graded)) == "20%")
        #expect(ReportCopy.tableHeard(.graded(graded)) == "61%")
        #expect(ReportCopy.tableInTune(.couldntHear(coverage: 0.12)) == "Couldn't hear you")
        #expect(ReportCopy.tableHeard(.couldntHear(coverage: 0.12)) == "12%")
        #expect(ReportCopy.tableInTune(.noMelody) == "No melody")
        #expect(ReportCopy.tableHeard(.noMelody) == "")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(ReportCopy.plotCaption(kind: .fullRun(from: 0), date: now, now: now).hasPrefix("Your full run from "))
        #expect(ReportCopy.plotCaption(kind: .retry(section: 3), date: now, now: now).hasPrefix("Your practice try from "))
    }
}
