import Foundation
import HighnoteCore
import HighnoteUI

/// One screen to render. A state marked `halfOnly` renders at the half size only. One marked `timingPanel` renders
/// the headphone timing popover's content alone, at its natural size, since a popover is a window of its own.
struct ScreenState {
    var name: String
    var halfOnly = false
    var timingPanel = false
    var build: @MainActor () -> FixtureScreen
}

/// Every state the renderer draws. Each starts from an idle screen on the made-up song and sets what it shows.
@MainActor
enum States {
    static var all: [ScreenState] {
        var states: [ScreenState] = [
            ScreenState(name: "idle-nothing-learned", build: idleNothingLearned),
            ScreenState(name: "idle-learned", build: idleLearned),
            ScreenState(name: "idle-model-loading", halfOnly: true) {
                let screen = idleNothingLearned()
                screen.pitchModelReady = false
                return screen
            },
            ScreenState(name: "idle-telemetry", halfOnly: true) {
                let screen = idleNothingLearned()
                screen.showsTelemetry = true
                screen.telemetryText =
                    "Microphone off  Music is paused  Model ready  Vocal model: not downloaded yet  Update 18 ms  Target trails now by 195 ms"
                return screen
            },
            ScreenState(name: "learning-early") {
                // A first listen has no melody until its first minute has been processed, so the band runs from the
                // start to the marker.
                learning(heard: 30, learned: nil)
            },
            // One batch is learned, and the marker is 20 seconds past it.
            ScreenState(name: "learning-mid") { learning(heard: 80, learned: [SongSpan(0, 60)]) },
            // A learned stretch inside the heard range splits the band in two.
            ScreenState(name: "learning-split-band") { learning(heard: 130, learned: [SongSpan(0, 60), SongSpan(90, 110)]) },
            ScreenState(name: "learning-wrapping") {
                // The listen has stopped hearing the song. The app keeps the band and the marker at the last position it
                // drew, which a window rendered once has never had, so this shows the wrap-up without them.
                let screen = learning(heard: 214, learned: [SongSpan(0, 165)])
                screen.heardSong = nil
                screen.phase = .finishing
                return screen
            },
            ScreenState(name: "learning-finishing-song") {
                // Finish Learning's listen, which plays only the parts that weren't learned: this one starts mid-song,
                // with learned stretches before and after it. Its time left counts all the listens.
                let screen = learning(heard: 105, learned: [SongSpan(0, 80), SongSpan(150, 214)])
                screen.purpose = .listen(SongSpan(80, 150))
                screen.listenProgress = ListenProgress(heard: 40, total: 130, finishing: true)
                return screen
            },
            ScreenState(name: "take-inside") {
                // Some notes off before the last second or so, which sits inside the band, so the past band shows both.
                take(
                    heard: 45,
                    singer: Fixtures.singerLine(from: 36, to: 43.7, inTune: 0.6, coverage: 0.97, seed: 1)
                        + Fixtures.singerLine(from: 43.7, to: 45, inTune: 1, coverage: 0.97, seed: 6))
            },
            ScreenState(name: "take-octave-under") {
                take(
                    heard: 45,
                    singer: Fixtures.singerLine(
                        from: 36, to: 45, inTune: 1, coverage: 0.97, octave: -12, octaveSpan: 41...45, seed: 2))
            },
            ScreenState(name: "take-silent") {
                take(
                    heard: 45,
                    singer: Fixtures.singerLine(from: 36, to: 45, inTune: 1, coverage: 0.97, seed: 3).map {
                        $0.song > 43.5 ? SongPoint(song: $0.song, midi: nil) : $0
                    })
            },
            ScreenState(name: "take-octave-jump") {
                take(
                    heard: 31.9,
                    singer: Fixtures.singerLine(
                        from: 22.9, to: 31.9, inTune: 1, coverage: 0.97, octave: -12, octaveSpan: 31.15...32.4, seed: 4))
            },
            ScreenState(name: "take-preparing", halfOnly: true) {
                let screen = idleNothingLearned()
                screen.phase = .preparing
                screen.purpose = .take(.fullRun(from: 0))
                screen.runTrack = Fixtures.lantern
                return screen
            },
            ScreenState(name: "practice-start") {
                // A practice starts from the report of a run, which the header names the part from.
                let screen = take(heard: 73.8, kind: .retry(section: 3), songRange: 73...100.76, singer: [])
                let report = stoppedRun()
                screen.report = report.report
                screen.songHistory = report.songHistory
                return screen
            },
            ScreenState(name: "take-unlearned") {
                let screen = take(
                    heard: 45, learned: false,
                    singer: Fixtures.singerLine(from: 36, to: 45, inTune: 0.9, coverage: 0.95, seed: 5))
                screen.usesLiveLine = true
                screen.vocalModel = .downloading(received: 120_000_000)
                return screen
            },
            ScreenState(name: "report-stopped-run", build: stoppedRun),
            ScreenState(name: "report-better-try") { try3(second: 0.204, third: nil) },
            ScreenState(name: "report-same-try") { try3(second: 0.204, third: 0.19) },
            ScreenState(name: "report-couldnt-hear", halfOnly: true, build: couldntHear),
            ScreenState(name: "report-spot-on", halfOnly: true, build: spotOn),
            ScreenState(name: "report-checking", build: checking),
            ScreenState(name: "report-no-lyrics", build: noLyrics),
            ScreenState(name: "report-rough-take", build: roughTake),
        ]
        states += problems.map { name, problem in
            ScreenState(name: "problem-\(name)", halfOnly: true) {
                let screen = idleNothingLearned()
                screen.problem = problem
                switch problem {
                case .musicNotRunning:
                    screen.nowPlaying = nil
                    screen.musicAccess = .musicNotRunning
                case .noSong: screen.nowPlaying = nil
                case .controlDenied:
                    screen.nowPlaying = nil
                    screen.musicAccess = .denied
                default: break
                }
                return screen
            }
        }
        states += [
            ScreenState(name: "notice-speakers", halfOnly: true) {
                let screen = idleNothingLearned()
                screen.outputPlaysIntoTheRoom = true
                screen.outputDeviceName = "Placeholder Speakers"
                return screen
            },
            ScreenState(name: "notice-silence", halfOnly: true) {
                let screen = idleNothingLearned()
                screen.showsSilenceWarning = true
                return screen
            },
            ScreenState(name: "notice-mic", halfOnly: true) {
                let screen = idleNothingLearned()
                let text = "Microphone access denied. Allow it under System Settings > Privacy & Security > Microphone."
                screen.micNotice = text
                return screen
            },
            ScreenState(name: "notice-pitch-model", halfOnly: true) {
                let screen = idleNothingLearned()
                let text = "Model missing. Run tmp/model-venv/bin/python -I scripts/convert_rmvpe.py"
                screen.pitchModelReady = false
                screen.pitchModelNotice = text
                return screen
            },
            ScreenState(name: "notice-vocal-failed", halfOnly: true) {
                let screen = idleNothingLearned()
                screen.vocalModel = .failed(.network)
                return screen
            },
            ScreenState(name: "timing-panel", halfOnly: true, timingPanel: true) {
                let screen = idleNothingLearned()
                screen.outputAdjustMilliseconds = 20
                return screen
            },
        ]
        return states
    }

    static let problems: [(String, TakeProblem)] = [
        ("music-not-running", .musicNotRunning),
        ("control-denied", .controlDenied),
        ("no-song", .noSong),
        ("music-failed", .musicFailed(-1728)),
        ("no-music-audio", .noMusicAudio),
        ("could-not-sync", .couldNotSync),
        ("mic-unavailable", .micUnavailable("Microphone access denied. Allow it under System Settings > Privacy & Security > Microphone.")),
        ("model-not-ready", .modelNotReady("Model missing. Run tmp/model-venv/bin/python -I scripts/convert_rmvpe.py")),
        ("output-changed", .outputChanged),
        ("different-song", .differentSong("Lantern Weather")),
        ("vocal-model-not-ready", .vocalModelNotReady),
    ]

    // MARK: Idle

    static func idleNothingLearned() -> FixtureScreen {
        let screen = FixtureScreen()
        screen.nowPlaying = Fixtures.lantern
        screen.vocalModel = .missing
        return screen
    }

    static func idleLearned() -> FixtureScreen {
        let screen = idleNothingLearned()
        screen.vocalModel = .ready
        screen.melody = Fixtures.learnedMelody(learned: [SongSpan(0, 214)])
        screen.melodyTrack = Fixtures.lantern
        screen.learnedWholeSong = Fixtures.lantern.storageID
        return screen
    }

    // MARK: Learning

    /// A silent listen under way at `heard`. `learned` nil is a listen that has no melody yet.
    static func learning(heard: Double, learned: [SongSpan]?) -> FixtureScreen {
        let screen = idleNothingLearned()
        screen.phase = .running
        screen.purpose = .listen(SongSpan(0, 215))
        screen.runTrack = Fixtures.lantern
        screen.heardSong = heard
        screen.listenProgress = ListenProgress(heard: heard, total: 215, finishing: false)
        screen.melody = learned.map { Fixtures.learnedMelody(learned: $0) }
        screen.melodyTrack = Fixtures.lantern
        return screen
    }

    // MARK: Takes

    /// The lyric line sung at `heard` and the one after it, as the controller shows them.
    static func lines(at heard: Double) -> (current: String?, next: String?) {
        let entries = Fixtures.entries
        guard let index = entries.lastIndex(where: { $0.time <= heard }) else {
            return (nil, entries.first { !$0.text.isEmpty && $0.time - heard < 8 }?.text)
        }
        let current = entries[index].text.isEmpty ? nil : entries[index].text
        let next = entries[(index + 1)...].first { !$0.text.isEmpty && $0.time - heard < 8 }?.text
        return (current, next)
    }

    /// A full run or a practice take under way at `heard`, with the singer's readings in song time. A take on a
    /// learned song draws the melody ahead of the playhead, and one on a song with nothing learned draws the live line.
    static func take(
        heard: Double, kind: TakeKind = .fullRun(from: 0), songRange: ClosedRange<Double> = 0...215, learned: Bool = true,
        singer: [SongPoint]
    ) -> FixtureScreen {
        let screen = idleNothingLearned()
        screen.phase = .running
        screen.purpose = .take(kind)
        screen.runTrack = Fixtures.lantern
        screen.heardSong = heard
        let shown = lines(at: heard)
        screen.currentLine = shown.current
        screen.nextLine = shown.next
        screen.runHasLyrics = true
        screen.listening = true

        let lane = FixtureLane()
        lane.nowValue = Fixtures.clock.anchorTapHost + heard + Fixtures.outputLatency
        lane.clock = Fixtures.clock
        lane.singer = singer.filter { $0.song <= heard - Fixtures.inputLatency && $0.song >= heard - 9 }.map {
            PitchPoint(time: Fixtures.clock.tapHost(song: $0.song) + Fixtures.singerLag, midi: $0.midi)
        }
        if learned {
            let melody = Fixtures.learnedMelody(learned: [SongSpan(0, 214)])
            lane.upcoming = UpcomingLine(melody: melody, songRange: songRange, threshold: Fixtures.threshold)
            screen.melody = melody
            screen.melodyTrack = Fixtures.lantern
            screen.vocalModel = .ready
        } else {
            // The live song line trails the position being heard by 0.18 s.
            lane.target = Fixtures.targetPoints(from: heard - 9, to: heard - 0.18).map {
                PitchPoint(time: Fixtures.clock.tapHost(song: $0.song), midi: $0.midi)
            }
        }
        screen.lane = lane
        return screen
    }

    // MARK: Reports

    private static func result(_ section: Int, _ outcome: SectionOutcome, melody: MelodySource = .learned) -> SectionResult {
        SectionResult(section: section, outcome: outcome, melody: melody)
    }

    /// The made-up song's full run that stopped at 125 s: one part spot on, one that couldn't be heard, and three
    /// weaker ones, with the rest not sung.
    private static func firstRun(
        sections: [SongSection], melody: MelodySource = .learned
    ) -> (summary: TakeSummary, tracks: TakeTracks) {
        Fixtures.take(
            1, kind: .fullRun(from: 0), minute: 20, songStart: 0, songEnd: 125, sections: sections,
            results: [
                result(0, Fixtures.grade(0.74, close: 0.9, median: -8, coverage: 0.88), melody: melody),
                result(1, .couldntHear(coverage: 0.12), melody: melody),
                result(2, Fixtures.grade(0.41, close: 0.72, median: 95, coverage: 0.79), melody: melody),
                result(3, Fixtures.grade(0.035, close: 0.2, median: -110, coverage: 0.66), melody: melody),
                result(4, Fixtures.grade(0.55, close: 0.8, median: -30, coverage: 0.83), melody: melody),
            ])
    }

    private static func retry(
        _ n: Int, section: Int, minute: Int, outcome: SectionOutcome, sections: [SongSection],
        melody: MelodySource = .learned
    ) -> (summary: TakeSummary, tracks: TakeTracks) {
        let part = sections[section]
        return Fixtures.take(
            n, kind: .retry(section: section), minute: minute, songStart: part.start - 3, songEnd: part.end + 0.6,
            sections: sections, results: [result(section, outcome, melody: melody)])
    }

    /// A report screen on a song, built from saved takes the way the app builds one from a history.
    private static func report(
        track: TrackInfo, source: SectionsSource, sections: [SongSection], entries: [LyricEntry],
        takes: [(summary: TakeSummary, tracks: TakeTracks)], retried: Int?
    ) -> FixtureScreen {
        let screen = FixtureScreen()
        let history = SongHistory(track: track, source: source, sections: sections, takes: takes.map(\.summary))
        screen.nowPlaying = track
        screen.report = TakeReport(history: history, lyricEntries: entries)
        screen.songHistory = history
        screen.takeTracks = Dictionary(uniqueKeysWithValues: takes.map { ($0.summary.id, $0.tracks) })
        screen.melody = Fixtures.learnedMelody(learned: [SongSpan(0, track.duration - 1)], duration: track.duration)
        screen.melodyTrack = track
        screen.vocalModel = .ready
        if let retried {
            screen.lastRetrySection = retried
            screen.lastComparison = history.comparison(section: retried)
        }
        return screen
    }

    static func lanternReport(takes: [(summary: TakeSummary, tracks: TakeTracks)], retried: Int?) -> FixtureScreen {
        report(
            track: Fixtures.lantern, source: .lyrics, sections: Fixtures.sections, entries: Fixtures.entries, takes: takes,
            retried: retried)
    }

    static func stoppedRun() -> FixtureScreen {
        lanternReport(takes: [firstRun(sections: Fixtures.sections)], retried: nil)
    }

    /// The stopped run, then a practice of part 3 at `second`, and optionally another at `third`.
    static func try3(second: Double, third: Double?) -> FixtureScreen {
        let sections = Fixtures.sections
        var takes = [
            firstRun(sections: sections),
            retry(2, section: 3, minute: 41, outcome: Fixtures.grade(second, median: -60, coverage: 0.7), sections: sections),
        ]
        if let third {
            takes.append(
                retry(3, section: 3, minute: 44, outcome: Fixtures.grade(third, median: -60, coverage: 0.72), sections: sections))
        }
        return lanternReport(takes: takes, retried: 3)
    }

    static func couldntHear() -> FixtureScreen {
        let sections = Fixtures.sections
        return lanternReport(
            takes: [
                firstRun(sections: sections),
                retry(2, section: 1, minute: 41, outcome: .couldntHear(coverage: 0.1), sections: sections),
            ], retried: 1)
    }

    static func spotOn() -> FixtureScreen {
        let sections = Fixtures.sections
        return lanternReport(
            takes: [
                firstRun(sections: sections),
                retry(2, section: 0, minute: 41, outcome: Fixtures.grade(0.74, close: 0.9, median: -6, coverage: 0.9), sections: sections),
            ], retried: 0)
    }

    /// Part 2's grade is from the mix while the clean melody for it is on its way.
    static func checking() -> FixtureScreen {
        let sections = Fixtures.sections
        let screen = lanternReport(
            takes: [
                firstRun(sections: sections, melody: .mix),
                retry(
                    2, section: 2, minute: 41, outcome: Fixtures.grade(0.45, close: 0.7, median: 80, coverage: 0.8),
                    sections: sections, melody: .mix),
            ], retried: 2)
        screen.checkingParts = [2]
        screen.learning[Fixtures.lantern.storageID] = LearningProgress(
            storageID: Fixtures.lantern.storageID, fraction: 0.4, fromTake: true, pending: [SongSpan(45, 60)])
        return screen
    }

    /// A song with no synced lyrics, split into 15-second parts, with four of them graded.
    static func noLyrics() -> FixtureScreen {
        let sections = SongSections.fixedWindows(duration: Fixtures.harbor.duration)
        let run = Fixtures.take(
            1, kind: .fullRun(from: 0), minute: 20, songStart: 0, songEnd: 60, sections: sections,
            results: [
                result(0, Fixtures.grade(0.62, close: 0.85, median: -12, coverage: 0.9)),
                result(1, Fixtures.grade(0.33, close: 0.6, median: 70, coverage: 0.8)),
                result(2, Fixtures.grade(0.08, close: 0.3, median: -180, coverage: 0.6)),
                result(3, Fixtures.grade(0.48, close: 0.78, median: 25, coverage: 0.84)),
            ])
        return report(
            track: Fixtures.harbor, source: .fixedWindows, sections: sections, entries: [], takes: [run], retried: nil)
    }

    /// A full run that stopped after part 0, sung against a melody that scoops into its phrases, slides between its notes,
    /// and leaves a stray fragment in a rest, with a slip of the pitch detector, an octave slip, a real wrong note, and a
    /// stretch sung 10 semitones under. Its grade is the grader's own against the learned melody.
    static func roughTake() -> FixtureScreen {
        let part = Fixtures.sections[Fixtures.roughPart]
        let melody = Fixtures.learnedMelody(learned: [SongSpan(0, 214)], melody: Fixtures.roughMelody)
        let singer = Fixtures.roughSinger()
        let outcome = TakeScorer.outcome(
            part, singer: singer, songStart: 0, songEnd: part.end + 1, melody: melody, alignment: 0,
            threshold: Fixtures.threshold)
        let summary = TakeSummary(
            id: Fixtures.id(1), date: Fixtures.date(minute: 20), kind: .fullRun(from: 0), songStart: 0,
            songEnd: part.end + 1, results: [SectionResult(section: part.id, outcome: outcome, melody: .learned)],
            alignment: 0)
        let tracks = TakeTracks(
            singer: singer, target: Fixtures.targetPoints(from: 0, to: part.end + 1, melody: Fixtures.roughMelody))
        let screen = lanternReport(takes: [(summary, tracks)], retried: nil)
        screen.melody = melody
        return screen
    }
}
