import Foundation
import Testing

@testable import HighnoteCore

extension ListenRig {
    /// Feeds the fake audio a take that starts where the player landed. A reading at the take's song time `s` carries the
    /// note of the stored song at `s + shift`, so the take's alignment with a melody that holds `testMelody` is `shift`.
    /// The song's line has 100 readings a second and the singer 187.5, placed in host time through the fake's
    /// latencies. With `drone`, the take's own line holds one note, which no lag can be found from. Returns the anchor.
    func feedTake(shift: Double, seconds: Double, drone: Bool = false) -> Double {
        let landed = player.position
        let anchor = player.lastPlayHost + 0.012
        audio.target = (0..<Int(seconds * 100)).map {
            PitchPoint(time: anchor + Double($0) * 0.01, midi: drone ? 60 : testMelody(landed + Double($0) * 0.01 + shift))
        }
        audio.singer = (0..<Int(seconds * 187.5)).map {
            PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: testMelody(landed + Double($0) / 187.5 + shift))
        }
        return anchor
    }

    /// Moves the clock to `seconds` after the anchor and ticks once, then waits for the alignment estimate that tick
    /// may have started.
    func tick(at seconds: Double, anchor: Double) async {
        clock.now = anchor + 0.2 + seconds
        await takes.tick()
        await takes.waitForEstimate()
    }

    /// Stops a take that is running and lets it finish.
    func endTake(anchor: Double, seconds: Double) async {
        clock.now = anchor + 0.2 + seconds
        await takes.tick()
        takes.requestStop()
        await takes.tick()
    }
}

@MainActor
@Suite struct TakeControllerLaneTests {
    private let scratch = FileManager.default.temporaryDirectory.appending(path: "highnote-lane-\(UUID().uuidString)")

    @Test func liveAlignmentSettlesAndEasesIn() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun()
        // The take's notes land 50 ms before the melody's, so the melody's song time is the take's plus 50 ms.
        let anchor = rig.feedTake(shift: 0.05, seconds: 60)
        _ = await rig.anchor()
        #expect(rig.takes.drawsUpcoming && rig.takes.alignment == 0 && rig.takes.alignmentTarget == nil)

        var steps: [Double] = []
        var firstEstimate: Int?
        var settled: Int?
        var previous = rig.takes.alignment
        for tick in 1...120 {
            await rig.tick(at: Double(tick) * 0.1, anchor: anchor)
            steps.append(abs(rig.takes.alignment - previous))
            previous = rig.takes.alignment
            if firstEstimate == nil, rig.takes.previousEstimate != nil {
                firstEstimate = tick
                // One estimate is not enough to follow.
                #expect(rig.takes.alignmentTarget == nil && rig.takes.alignment == 0)
            }
            if settled == nil, rig.takes.alignmentTarget != nil { settled = tick }
        }
        let first = try #require(firstEstimate)
        let second = try #require(settled)
        #expect(second > first)
        // The first estimate can't come before 300 voiced readings, 1.5 s after the take landed.
        #expect(first >= 47 && second <= 80, "first \(first), settled \(second)")
        #expect(abs(try #require(rig.takes.alignmentTarget) - 0.05) < 0.003)
        #expect(steps.max()! <= LiveAlignment.stepSeconds + 1e-12, "the largest step is \(steps.max()!)")
        #expect(abs(rig.takes.alignment - 0.05) < 0.003)
    }

    @Test func aHeldNoteGivesNothingToFollow() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun()
        let anchor = rig.feedTake(shift: 0.05, seconds: 60, drone: true)
        _ = await rig.anchor()
        for tick in 1...120 { await rig.tick(at: Double(tick) * 0.1, anchor: anchor) }
        #expect(rig.takes.previousEstimate == nil && rig.takes.alignmentTarget == nil && rig.takes.alignment == 0)
    }

    @Test func aTakeIsGradedAndSavedWithItsWholeLinesAlignmentNotTheDrawnOne() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun()
        let anchor = rig.feedTake(shift: 0.05, seconds: 90)
        _ = await rig.anchor()

        // Stop while the drawn alignment is still on its way to the 50 ms the take's line settled on.
        var tick = 0
        while rig.takes.alignment < 0.02 && tick < 200 {
            tick += 1
            await rig.tick(at: Double(tick) * 0.1, anchor: anchor)
        }
        let drawn = rig.takes.alignment
        #expect(drawn >= 0.02 && drawn < 0.045 && rig.takes.alignmentTarget != nil, "drawn \(drawn)")
        await rig.endTake(anchor: anchor, seconds: Double(tick) * 0.1 + 0.1)

        let summary = try #require(rig.takes.history?.takes.last)
        #expect(abs(try #require(summary.alignment) - 0.05) < 0.002, "\(String(describing: summary.alignment))")
        // The lane is back to the take-free layout, with nothing left of the live alignment.
        #expect(!rig.takes.drawsUpcoming && rig.takes.alignment == 0 && rig.takes.alignmentTarget == nil)
        #expect(rig.takes.upcoming == nil)
    }

    @Test func aTakeDrawsUpcomingNotesOnlyWhereTheMelodyHasSome() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(60, 215)]))
        // From 100 s the take plays only what isn't learned, so it keeps the lane as it is.
        await rig.takes.startFullRun(from: 100)
        #expect(rig.takes.phase == .running && !rig.takes.drawsUpcoming)
        rig.takes.requestStop()
        await rig.takes.tick()

        // From 40 s it plays the learned stretch up to 60 s.
        await rig.takes.startFullRun(from: 40)
        let landed = rig.player.position
        let range = try #require(rig.takes.upcoming?.songRange)
        #expect(range.lowerBound == landed && abs(range.upperBound - (215 - TakeController.endMarginSeconds)) < 1e-9)
        #expect(rig.takes.drawsUpcoming)
        let anchor = rig.feedTake(shift: 0, seconds: 10)
        _ = await rig.anchor()
        await rig.endTake(anchor: anchor, seconds: 8)
        #expect(rig.takes.phase == .idle && !rig.takes.drawsUpcoming)

        // A song with nothing learned is listened to first, and the listen has no lane to draw.
        let fresh = ListenRig()
        await fresh.takes.startFullRun()
        #expect(fresh.takes.purpose == .listen(SongSpan(0, 215)) && !fresh.takes.drawsUpcoming)
    }

    @Test func aTakeOnAModelessSongSaysSoOnlyWhereTheMelodyDoesntReach() async throws {
        // Everything learned: the take uses the stored line and has nothing to say, with or without the model.
        let learned = ListenRig(learner: FakeLearner(canLearn: false))
        await learned.show(learned.melody(unlearned: []))
        await learned.takes.startFullRun()
        #expect(learned.takes.phase == .running && !learned.takes.usesLiveLine)

        // A stretch that isn't learned is graded against the mix, until the model is ready.
        let partly = ListenRig(learner: FakeLearner(canLearn: false))
        await partly.show(partly.melody(unlearned: [SongSpan(100, 120)]))
        await partly.takes.startFullRun(from: 130)
        #expect(!partly.takes.usesLiveLine)
        partly.takes.requestStop()
        await partly.takes.tick()
        await partly.takes.startFullRun()
        #expect(partly.takes.usesLiveLine)
        // The model arrives, and the message goes with no new run.
        partly.learner.canLearn = true
        #expect(!partly.takes.usesLiveLine)
    }

    /// What the lane and the window show while a run is wrapping up.
    @MainActor
    private final class Wrapping {
        var phase: TakePhase?
        var range: ClosedRange<Double>?
        var heard: Double?
        var line: String?
        var notes: [Double] = []
    }

    private static let otherSong = TrackInfo(
        title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")

    @Test(arguments: ListenExit.allCases)
    func theLaneShowsNothingTheRunWillNotPlayOnceItIsEnding(exit: ListenExit) async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun()
        let landed = rig.player.position
        let anchor = rig.feedTake(shift: 0, seconds: 60)
        _ = await rig.anchor()
        func song(_ host: Double) -> Double { landed + host - anchor }
        let latency = rig.audio.outputLatency

        // A poll sees Music playing the song, and then the run is ended while the notes ahead are on the lane.
        await rig.tick(at: 4.8, anchor: anchor)
        let wrapping = Wrapping()
        let takes = rig.takes
        let clock = rig.clock
        clock.onSleep = { seconds in
            MainActor.assumeIsolated {
                guard seconds == TakeController.settleSeconds, wrapping.phase == nil else { return }
                wrapping.phase = takes.phase
                wrapping.range = takes.upcoming?.songRange
                wrapping.heard = takes.heardSong
                wrapping.line = takes.currentLine
                // What a frame of the lane draws now, in the take's song time.
                guard let upcoming = takes.upcoming, let songClock = takes.clock else { return }
                let window = LearnedLane.window(now: clock.now, drawsUpcoming: true)
                wrapping.notes = LearnedLane.target(
                    melody: upcoming.melody, clock: songClock, alignment: takes.alignment, outputLatency: latency,
                    live: [], from: window.from, to: window.to, runSong: upcoming.songRange, threshold: upcoming.threshold
                ).map { songClock.song(tapHost: $0.time - latency) }
            }
        }
        let stopHost = anchor + 5.3
        switch exit {
        case .stop:
            rig.clock.now = stopHost
            rig.takes.requestStop()
            await rig.takes.tick()
        case .stopNow:
            rig.clock.now = stopHost
            await rig.takes.stopNow()
        case .outputChanged:
            rig.clock.now = stopHost
            rig.takes.requestStop(because: .outputChanged)
            await rig.takes.tick()
        case .userPaused:
            rig.player.state = .paused
            rig.clock.now = anchor + 6.5
            await rig.takes.tick()
        case .musicQuit:
            rig.player.statusError = .notRunning
            rig.clock.now = anchor + 6.5
            await rig.takes.tick()
        case .trackChanged:
            rig.player.track = Self.otherSong
            rig.clock.now = anchor + 6.5
            await rig.takes.tick()
        }

        // While the run wraps up the lane keeps its layout, shows notes only up to the audio it can vouch for, which is
        // where Highnote stopped Music or the last poll that saw it playing, and the window shows no position or line.
        #expect(wrapping.phase == .finishing)
        let ends = song(exit.ours ? stopHost : anchor + 5)
        let range = try #require(wrapping.range)
        #expect(range.lowerBound == landed && abs(range.upperBound - ends) < 1e-9, "\(range) against \(ends)")
        #expect(wrapping.heard == nil && wrapping.line == nil)
        let last = try #require(wrapping.notes.max())
        #expect(last <= ends + 1e-9 && last >= ends - 0.011, "the lane draws up to \(last), not \(ends)")
        #expect(rig.takes.phase == .idle && !rig.takes.drawsUpcoming)
    }

    @Test func theLaneKeepsItsPlayheadFromTheMomentTheTapOpensAndGivesItBackWhenARunDoesNotStart() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: []))
        // The lane is on screen as soon as the tap is open, which is before the run is running.
        let takes = rig.takes
        final class Seen: @unchecked Sendable { var phase: TakePhase?; var draws: Bool? }
        let seen = Seen()
        rig.audio.onStart = {
            MainActor.assumeIsolated {
                seen.phase = takes.phase
                seen.draws = takes.drawsUpcoming
            }
        }
        await rig.takes.startFullRun()
        #expect(seen.phase == .preparing && seen.draws == true)
        #expect(rig.takes.phase == .running && rig.takes.drawsUpcoming)
        rig.takes.requestStop()
        await rig.takes.tick()

        // A run that fails after the tap opened leaves no layout behind for the next one.
        rig.player.playError = .failed(1)
        await rig.takes.startFullRun()
        #expect(seen.draws == true)
        #expect(rig.takes.phase == .idle && rig.takes.problem != nil && !rig.takes.drawsUpcoming)
    }

    @Test func theWindowShowsNoPositionBeforeTheAudioHasReachedTheListener() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun()
        let landed = rig.player.position
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 1_000, leadingZeroSeconds: 0.003)
        // The tap has the first samples, and the listener hears them 160 ms later.
        rig.clock.now = anchor + 0.05
        await rig.takes.tick()
        #expect(rig.takes.clock != nil)
        rig.clock.now = anchor + 0.1
        await rig.takes.tick()
        #expect(rig.takes.heardSong == landed)
        rig.clock.now = anchor + 0.5
        await rig.takes.tick()
        #expect(abs(try #require(rig.takes.heardSong) - (landed + 0.5 - rig.audio.outputLatency)) < 1e-9)
    }

    @Test func anEstimateThatReturnsAfterItsTakeEndedMovesNothingInTheNextOne() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: []))
        let gate = LoadGate()
        rig.takes.alignEstimator = { line, melody, threshold, from, to in
            let found = LineAligner.align(
                line, to: melody, threshold: threshold, from: from, to: to, minimumFrames: LiveAlignment.minimumFrames)
            await gate.pass(UUID())
            return found
        }
        await rig.takes.startFullRun()
        let anchor = rig.feedTake(shift: 0.05, seconds: 60)
        _ = await rig.anchor()
        // Tick until an estimate is on its way, and hold it there.
        var tick = 0
        while rig.takes.estimateTask == nil, tick < 200 {
            tick += 1
            rig.clock.now = anchor + 0.2 + Double(tick) * 0.1
            await rig.takes.tick()
        }
        #expect(rig.takes.estimateTask != nil)
        await gate.waitForLoads(1)
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.takes.phase == .idle && rig.takes.estimateTask == nil)

        // The next take begins, and then the first one's estimate comes back, agreeing with a 50 ms shift.
        await rig.takes.startFullRun()
        _ = rig.feedTake(shift: 0.05, seconds: 60)
        _ = await rig.anchor()
        await gate.open()
        await rig.takes.waitForEstimate()
        #expect(rig.takes.previousEstimate == nil && rig.takes.alignmentTarget == nil && rig.takes.alignment == 0)
    }
}
