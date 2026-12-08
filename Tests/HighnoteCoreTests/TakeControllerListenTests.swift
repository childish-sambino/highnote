import Foundation
import Synchronization
import Testing

@testable import HighnoteCore

/// A take controller with a fake learner, for the runs that learn.
@MainActor
struct ListenRig {
    let clock = FakeClock()
    let log = CallLog()
    let player: FakePlayer
    let audio: FakeAudio
    let learner: FakeLearner
    let takes: TakeController
    let events = EventLog()

    init(playerState: PlayerState = .paused, learner: FakeLearner = FakeLearner(), store: SongHistoryStore? = nil) {
        let clock = clock
        player = FakePlayer(clock: clock, log: log, state: playerState)
        audio = FakeAudio(clock: clock, log: log)
        self.learner = learner
        takes = TakeController(
            player: player, audio: audio, lyrics: FakeLyrics(), store: store, learner: learner, now: { clock.now },
            sleep: { clock.sleep($0) })
        let events = events
        takes.onEvent = { events.add($0) }
    }

    var track: TrackInfo { player.track! }

    /// Gives the fake tap a segment that starts 12 ms after `play` and audio that starts a little after it, and
    /// ticks once so the run anchors. Returns the anchor.
    func anchor() async -> Double {
        let anchor = player.lastPlayHost + 0.012
        audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 1_000, leadingZeroSeconds: 0.003)
        audio.captureTimes = CaptureTimes(
            armedFrom: anchor, firstSound: anchor + 0.05, end: anchor + 1_000, silenceFrom: nil, sealed: false)
        clock.now = anchor + 0.2
        await takes.tick()
        return anchor
    }

    /// Ticks every half second until the run ends on its own, as one that reaches its stop point does.
    func playOut(from anchor: Double) async {
        var n = 1
        while takes.phase == .running, n < 1_000 {
            clock.now = anchor + 0.2 + 0.5 * Double(n)
            await takes.tick()
            n += 1
        }
    }

    /// A melody of the song with every stretch learned but `gaps`.
    func melody(unlearned gaps: [SongSpan]) -> LearnedMelody {
        var melody = LearnedMelody(duration: track.duration)
        let frames = (0..<Int(track.duration * 100)).map { k in
            MelodyFrame(midi: testMelody(Double(k) * 0.01), peak: 0.9) as MelodyFrame?
        }
        melody.merge(frames, firstFrame: 0, keep: SongSpans.subtract([SongSpan(0, track.duration - 1)], gaps))
        return melody
    }

    /// Puts the melody on screen, as it is when Music has the song loaded.
    func show(_ melody: LearnedMelody) async {
        learner.loads[track.storageID] = .found(melody)
        await takes.refreshIdle()
    }

    func tapEvents() -> [TakeEvent] { events.all }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [TakeEvent] = []
    func add(_ event: TakeEvent) { lock.lock(); events.append(event); lock.unlock() }
    var all: [TakeEvent] { lock.lock(); defer { lock.unlock() }; return events }
}

private let otherSong = TrackInfo(
    title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")

/// How a run that is on its way gets out.
enum ListenExit: CaseIterable, CustomTestStringConvertible {
    case stop, stopNow, outputChanged, userPaused, musicQuit, trackChanged

    var testDescription: String { "\(self)" }
    /// Highnote ended it, so its own stop time is trusted. Otherwise the last poll that saw Music playing is.
    var ours: Bool { self == .stop || self == .stopNow || self == .outputChanged }
}

@MainActor
@Suite struct TakeControllerListenTests {
    private let scratch = FileManager.default.temporaryDirectory.appending(path: "highnote-listen-\(UUID().uuidString)")

    @Test func aFirstTakeOnAnUnlearnedSongListensSilentlyWithTheMicClosed() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.takes.startFullRun()
        #expect(!rig.takes.usesLiveLine)

        // The tap is open and muted, the mic never is, and the whole song is the run.
        #expect(rig.log.calls.contains("listen silently") && !rig.log.calls.contains("listen"))
        #expect(rig.log.calls.contains("seek 0.0"))
        #expect(rig.audio.muted && rig.audio.capturing)
        #expect(rig.takes.purpose == .listen(SongSpan(0, 215)))

        let anchor = await rig.anchor()
        #expect(rig.audio.armedFrom == anchor)
        await rig.playOut(from: anchor)

        #expect(rig.takes.phase == .idle && rig.takes.purpose == nil && rig.takes.listenProgress == nil)
        #expect(!rig.audio.listening && !rig.audio.muted)
        let calls = rig.log.calls
        let pause = try #require(calls.lastIndex(of: "pause"))
        #expect(pause < (try #require(calls.lastIndex(of: "stop listening"))) && calls.last == "stop listening")
        // Everything the first listen heard is learned, from the start of the song to its end.
        let learned = try #require(rig.learner.learned.last)
        #expect(learned.heard.usable == SongSpan(0, 215) && learned.toLearn == [SongSpan(0, 215)])
        #expect(!learned.fromTake && learned.alignment == 0 && learned.track == rig.track)
        // It handed over what it had heard about once a second as it went, each time a little more.
        let ends = rig.learner.soFar.map(\.usable.end)
        #expect(ends.count > 150 && ends == ends.sorted() && rig.learner.soFar.allSatisfy { $0.usable.start == 0 })
        // A listen is not a take.
        #expect(rig.takes.lastRecord == nil && rig.takes.history == nil)
        // It isn't learned until the learner has finished what the listen handed it.
        #expect(rig.takes.wholeListenSong == rig.track.storageID && rig.takes.learnedWholeSong == nil)
        #expect(rig.learner.yielding.first == false && rig.learner.yielding.last == false)

        await rig.takes.startNextQueuedRun()
        #expect(rig.takes.phase == .idle && rig.log.calls == calls)
    }

    @Test(arguments: ListenExit.allCases)
    func everyWayOutOfAListenPausesAndClosesTheTap(exit: ListenExit) async throws {
        let rig = ListenRig()
        // 40 to 70 and 150 to 180 are left, so a second listen is queued behind the first.
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70), SongSpan(150, 180)]))
        await rig.takes.finishLearning()
        #expect(rig.takes.purpose == .listen(SongSpan(40, 70)))
        #expect(rig.log.calls.contains("seek 28.0"))
        let landed = rig.player.position
        let anchor = await rig.anchor()
        func song(_ host: Double) -> Double { landed + host - anchor }

        // A poll sees Music playing the song.
        rig.clock.now = anchor + 5
        await rig.takes.tick()
        #expect(rig.takes.phase == .running)

        let playIndex = try #require(rig.log.calls.lastIndex(of: "play"))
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
            rig.player.track = otherSong
            rig.clock.now = anchor + 6.5
            await rig.takes.tick()
        }

        #expect(rig.takes.phase == .idle && !rig.audio.listening && !rig.audio.muted)
        // Music is paused once when Highnote ended the run, and never again over the user's own pause or quit.
        #expect(rig.log.calls[playIndex...].filter { $0 == "pause" }.count == (exit.ours ? 1 : 0))
        #expect(rig.takes.problem == (exit == .outputChanged ? .outputChanged : nil))
        // The audio is trusted up to where Highnote stopped it, or the last poll that saw the song playing, less 0.5 s.
        let usable = try #require(rig.learner.learned.last).heard.usable
        let trusted = exit.ours ? stopHost : anchor + 5
        #expect(abs(usable.end - (song(trusted) - 0.5)) < 1e-6, "\(usable)")
        #expect(abs(usable.start - (song(anchor + 0.05) + 0.5)) < 1e-6)

        // Nothing is queued behind a run that ended this way.
        let calls = rig.log.calls
        await rig.takes.startNextQueuedRun()
        #expect(rig.log.calls == calls && rig.takes.phase == .idle)
        #expect(rig.takes.lastRecord == nil)
    }

    @Test func singNowInsteadStopsTheListenThenStartsTheTake() async throws {
        let rig = ListenRig()
        await rig.takes.startFullRun(from: 30)
        #expect(rig.takes.purpose == .listen(SongSpan(0, 215)))
        let anchor = await rig.anchor()
        rig.clock.now = anchor + 4
        await rig.takes.tick()

        rig.takes.singNowInstead()
        rig.clock.now = anchor + 4.2
        await rig.takes.tick()
        #expect(rig.takes.phase == .idle && !rig.audio.listening)
        #expect(!rig.log.calls.contains("listen"))
        let stopped = try #require(rig.log.calls.lastIndex(of: "stop listening"))

        await rig.takes.startNextQueuedRun()
        // The take opens the mic after the listen closed the tap, and starts where the person asked.
        let listen = try #require(rig.log.calls.lastIndex(of: "listen"))
        #expect(listen > stopped && rig.log.calls[stopped...].contains("seek 30.0"))
        #expect(rig.takes.phase == .running && rig.takes.purpose == .take(.fullRun(from: 30)))
        #expect(!rig.audio.muted)
        // It learns from its own audio instead of listening again.
        #expect(rig.audio.capturing && rig.learner.requestedModel == 0)
    }

    @Test func finishLearningPlaysOnlyTheGapsAndStopsWhenAsked() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70), SongSpan(100, 130), SongSpan(170, 200)]))
        #expect(rig.takes.remainingToLearn == 90)
        // Each listen plays from 12 s before its part to 12 s after it, and the button counts all of that.
        #expect(rig.takes.finishLearningLeft == 162)

        await rig.takes.finishLearning()
        #expect(rig.takes.purpose == .listen(SongSpan(40, 70)))
        #expect(rig.log.calls.filter { $0.hasPrefix("seek") } == ["seek 28.0"])
        let first = await rig.anchor()
        // Five seconds in, the listen is still in its run-up, and the panel is already counting.
        rig.clock.now = first + 5
        await rig.takes.tick()
        let early = try #require(rig.takes.listenProgress)
        #expect(early.finishing && early.total == 162 && abs(early.heard - 4.86) < 0.3, "\(early)")
        rig.clock.now = first + 15
        await rig.takes.tick()
        let progress = try #require(rig.takes.listenProgress)
        #expect(progress.finishing && progress.total == 162 && abs(progress.heard - 14.86) < 0.3, "\(progress)")
        await rig.playOut(from: first)

        // The first listen reached 82 s on its own, so the second starts when asked.
        #expect(rig.takes.phase == .idle && rig.log.calls.filter { $0.hasPrefix("seek") } == ["seek 28.0"])
        await rig.takes.startNextQueuedRun()
        #expect(rig.log.calls.filter { $0.hasPrefix("seek") } == ["seek 28.0", "seek 88.0"])
        #expect(rig.takes.purpose == .listen(SongSpan(100, 130)))
        #expect(rig.log.calls.filter { $0 == "listen silently" }.count == 2 && !rig.log.calls.contains("listen"))
        let second = await rig.anchor()
        rig.clock.now = second + 3
        await rig.takes.tick()
        // The first listen's 54 s are done, and the second's count on from there.
        let next = try #require(rig.takes.listenProgress)
        #expect(next.total == 162 && abs(next.heard - 56.86) < 0.3, "\(next)")

        // A Stop clears what is left, and nothing starts by itself.
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.takes.phase == .idle)
        let calls = rig.log.calls
        await rig.takes.startNextQueuedRun()
        #expect(rig.log.calls == calls)
    }

    @Test func gapsCloserThanTheirRunUpsAreOneListen() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70), SongSpan(75, 90), SongSpan(150, 180)]))
        await rig.takes.finishLearning()
        #expect(rig.takes.purpose == .listen(SongSpan(40, 90)))
        let anchor = await rig.anchor()
        await rig.playOut(from: anchor)
        await rig.takes.startNextQueuedRun()
        #expect(rig.takes.purpose == .listen(SongSpan(150, 180)))
    }

    @Test func aPartlyLearnedSongTakesWithoutListeningAndLearnsTheRest() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(100, 215)]))
        await rig.takes.startFullRun(from: 90)
        #expect(rig.takes.purpose == .take(.fullRun(from: 90)))
        #expect(rig.log.calls.contains("listen") && !rig.log.calls.contains("listen silently"))
        #expect(rig.audio.capturing && !rig.audio.muted)
        #expect(rig.learner.requestedModel == 0 && rig.learner.prepared == 1)
        #expect(rig.learner.yielding.first == true)

        let anchor = await rig.anchor()
        rig.clock.now = anchor + 40
        await rig.takes.tick()
        rig.takes.requestStop()
        await rig.takes.tick()

        // The take's own audio covers 100 s to where it stopped, and that is what is left to learn from it.
        let learned = try #require(rig.learner.learned.last)
        let usable = learned.heard.usable
        #expect(learned.fromTake && learned.toLearn == [SongSpan(100, usable.end)] && usable.end > 125)
        #expect(rig.takes.lastRecord != nil)
        #expect(rig.learner.yielding.last == false)
    }

    @Test func aFullyLearnedSongKeepsNoAudioAndLoadsNothing() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun(from: 20)
        #expect(!rig.audio.capturing && rig.learner.prepared == 0)
        #expect(rig.takes.remainingToLearn == nil)
        let anchor = await rig.anchor()
        rig.clock.now = anchor + 10
        await rig.takes.tick()
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.learner.learned.isEmpty && rig.audio.armedFrom == nil)
    }

    @Test func aMissingModelIsRequestedAndTheTakeUsesTheLiveLine() async throws {
        let rig = ListenRig(learner: FakeLearner(canLearn: false))
        await rig.takes.startFullRun()
        #expect(rig.learner.requestedModel == 1)
        #expect(rig.takes.purpose == .take(.fullRun(from: 0)))
        #expect(rig.log.calls.contains("listen") && !rig.log.calls.contains("listen silently"))
        #expect(!rig.audio.capturing && rig.learner.prepared == 0)
        // The take says so, until the model is ready.
        #expect(rig.takes.usesLiveLine)
        let anchor = await rig.anchor()
        rig.clock.now = anchor + 5
        await rig.takes.tick()
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.takes.phase == .idle && rig.takes.usesLiveLine)

        rig.learner.canLearn = true
        #expect(!rig.takes.usesLiveLine)
        await rig.takes.startFullRun()
        #expect(rig.takes.phase == .running && !rig.takes.usesLiveLine)
    }

    @Test func aMelodyThatCantBeReadIsNeitherListenedForNorLearnedFrom() async throws {
        let learner = FakeLearner()
        let rig = ListenRig(learner: learner)
        learner.loads[rig.track.storageID] = .unreadable
        await rig.takes.startFullRun()
        #expect(rig.takes.purpose == .take(.fullRun(from: 0)) && !rig.audio.capturing)
        let anchor = await rig.anchor()
        rig.clock.now = anchor + 5
        await rig.takes.tick()
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(learner.learned.isEmpty)
    }

    @Test func aStopWhileTheMelodyLoadsSendsNothingToMusic() async throws {
        let learner = FakeLearner()
        let rig = ListenRig(learner: learner)
        learner.onLoad = { [takes = rig.takes] in takes.requestStop() }
        await rig.takes.startFullRun()
        #expect(!rig.log.calls.contains("play") && !rig.log.calls.contains("pause"))
        #expect(!rig.log.calls.contains { $0.hasPrefix("seek") || $0.hasPrefix("listen") })
        #expect(rig.takes.phase == .idle && rig.takes.purpose == nil)
    }

    @Test func aListenThatHeardNothingStillClosesTheLearnersRun() async throws {
        let rig = ListenRig()
        await rig.takes.startFullRun()
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 10, leadingZeroSeconds: 0.003)
        // The capture never found a sound.
        rig.audio.captureTimes = CaptureTimes(armedFrom: anchor, firstSound: nil, end: anchor + 10, silenceFrom: nil, sealed: false)
        rig.clock.now = anchor + 0.2
        await rig.takes.tick()
        rig.clock.now = anchor + 3
        await rig.takes.tick()
        rig.takes.requestStop()
        await rig.takes.tick()

        let learned = try #require(rig.learner.learned.last)
        #expect(learned.toLearn.isEmpty && !learned.fromTake)
        #expect(rig.learner.soFar.isEmpty)
    }

    @Test func aLaterListenLinesItsLineUpWithWhatWasLearnedBeforeAndLearnsThroughThatOffset() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70)]))
        await rig.takes.finishLearning()
        let landed = rig.player.position
        let anchor = rig.player.lastPlayHost + 0.012
        // The run's song time is 40 ms behind the stored song's: each reading carries the note 40 ms ahead.
        rig.audio.target = (0..<5_400).map { i in
            PitchPoint(time: anchor + Double(i) * 0.01, midi: testMelody(landed + Double(i) * 0.01 + 0.04))
        }
        _ = await rig.anchor()
        await rig.playOut(from: anchor)

        let learned = try #require(rig.learner.learned.last)
        #expect(abs(learned.alignment - 0.04) < 0.002, "\(learned.alignment)")
        let aligned = rig.tapEvents().compactMap { event -> (Double?, Int)? in
            if case .aligned(_, let lag, let frames, _) = event { return (lag, frames) }
            return nil
        }
        #expect(aligned.count == 1 && abs((aligned[0].0 ?? .nan) - 0.04) < 0.002 && aligned[0].1 >= 300)
        // Only the unlearned stretch is left to learn from it.
        #expect(learned.toLearn == SongSpans.intersect([SongSpan(40, 70)], [learned.heard.usable]))
    }

    @Test(arguments: ["a full run", "a retry"])
    func aQueuedListenNeverFollowsARunThePersonStarts(kind: String) async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        try store.save(
            SongHistory(track: rig.track, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 215)))
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70), SongSpan(100, 130)]))
        await rig.takes.finishLearning()
        let first = await rig.anchor()
        await rig.playOut(from: first)
        // The first listen reached its own end, so the second is waiting to be asked for. Then the person starts a take.
        #expect(rig.takes.phase == .idle)
        if kind == "a full run" { await rig.takes.startFullRun(from: 150) } else { await rig.takes.retry(section: 3) }
        guard case .take? = rig.takes.purpose else {
            Issue.record("the take didn't start: \(String(describing: rig.takes.purpose))")
            return
        }
        // The take plays to its own end, which is when the next queued run would be asked for.
        let anchor = await rig.anchor()
        await rig.playOut(from: anchor)
        #expect(rig.takes.phase == .idle)

        let calls = rig.log.calls
        await rig.takes.startNextQueuedRun()
        #expect(rig.log.calls == calls && rig.takes.phase == .idle)
        #expect(!rig.log.calls.contains("seek 88.0"))
    }

    @Test func aWholeSongListenIsLearnedOnlyOnceTheLearnerHasFinishedIt() async throws {
        let rig = ListenRig()
        await rig.takes.startFullRun()
        let anchor = await rig.anchor()
        await rig.playOut(from: anchor)
        await rig.takes.refreshIdle()
        let id = rig.track.storageID
        #expect(rig.takes.wholeListenSong == id)

        // The learner is still working: the first stretch has landed, and the rest is on its way.
        rig.learner.progressBySong[id] = LearningProgress(
            storageID: id, fraction: 0.4, fromTake: false, pending: [SongSpan(100, 214)])
        rig.learner.onLearned?(rig.track, rig.melody(unlearned: [SongSpan(100, 215)]), [SongSpan(0, 100)])
        #expect(rig.takes.remainingToLearn == 114)
        #expect(rig.takes.learnedWholeSong == nil && rig.takes.finishLearningLeft == nil)

        // The rest lands. Nothing is left, so there is nothing to finish either.
        rig.learner.progressBySong[id] = nil
        rig.learner.onLearned?(rig.track, rig.melody(unlearned: []), [SongSpan(100, 214)])
        #expect(rig.takes.learnedWholeSong == id && rig.takes.finishLearningLeft == nil)
    }

    @Test func aSongWithExcerptsWaitingHidesItsOwnFinishLearningWhateverElseIsLearned() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70)]))
        #expect(rig.takes.finishLearningLeft == 54)

        // The learner is busy with another song, which says nothing about this one.
        rig.learner.progressBySong[otherSong.storageID] = LearningProgress(
            storageID: otherSong.storageID, fraction: 0.5, fromTake: true, pending: [SongSpan(10, 50)])
        #expect(rig.takes.finishLearningLeft == 54)

        // Its own excerpts are waiting behind that song's, so there is nothing to finish until they land.
        let id = rig.track.storageID
        rig.learner.progressBySong[id] = LearningProgress(storageID: id, fraction: 0, fromTake: true, pending: [SongSpan(40, 70)])
        #expect(rig.takes.finishLearningLeft == nil)
        rig.learner.progressBySong[id] = nil
        #expect(rig.takes.finishLearningLeft == 54)
    }

    @Test func aCaptureThatBrokeMidListenLeavesPartsToFinish() async throws {
        let rig = ListenRig()
        await rig.takes.startFullRun()
        let anchor = await rig.anchor()
        // The tap's stream broke at 100 s, and what came after couldn't be placed.
        rig.audio.captureTimes = CaptureTimes(
            armedFrom: anchor, firstSound: anchor + 0.05, end: anchor + 100, silenceFrom: nil, sealed: true)
        await rig.playOut(from: anchor)
        await rig.takes.refreshIdle()

        // The listen played to the end of the song, but only 100 s of it were heard.
        let usable = try #require(rig.learner.learned.last).heard.usable
        #expect(usable.end > 99 && usable.end < 100, "\(usable)")
        rig.learner.onLearned?(rig.track, rig.melody(unlearned: [SongSpan(99.5, 215)]), [SongSpan(0, 99.5)])
        #expect(rig.takes.wholeListenSong == rig.track.storageID && rig.takes.learnedWholeSong == nil)
        // The part left is 99.5 s to the last second, and its listen plays from 12 s before it to the end.
        #expect(abs((rig.takes.finishLearningLeft ?? 0) - 127.2) < 1e-6)
    }

    @Test func aQueuedListenIsDroppedWhenTheLearnerCantLearnAnymore() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70), SongSpan(100, 130)]))
        await rig.takes.finishLearning()
        let first = await rig.anchor()
        await rig.playOut(from: first)
        #expect(rig.takes.phase == .idle)

        // The vocal model can't be used now, so a listen would only mute Music and learn nothing.
        rig.learner.canLearn = false
        let calls = rig.log.calls
        await rig.takes.startNextQueuedRun()
        #expect(rig.takes.problem == .vocalModelNotReady && rig.takes.phase == .idle)
        #expect(rig.log.calls.filter { $0 == "listen silently" }.count == 1)
        #expect(!rig.log.calls.dropFirst(calls.count).contains { $0 == "play" || $0.hasPrefix("seek") })
        #expect(rig.learner.requestedModel == 1)

        rig.learner.canLearn = true
        let after = rig.log.calls
        await rig.takes.startNextQueuedRun()
        #expect(rig.log.calls == after)
    }

    @Test func aListenEndsWhenTheLearnerStopsBeingAbleToLearn() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(40, 70), SongSpan(100, 130)]))
        await rig.takes.finishLearning()
        let anchor = await rig.anchor()
        rig.clock.now = anchor + 3
        await rig.takes.tick()
        #expect(rig.takes.phase == .running)

        rig.learner.canLearn = false
        rig.clock.now = anchor + 3.1
        await rig.takes.tick()
        #expect(rig.takes.phase == .idle && rig.takes.problem == .vocalModelNotReady)
        #expect(!rig.audio.listening && !rig.audio.muted && rig.player.state == .paused)
        let calls = rig.log.calls
        await rig.takes.startNextQueuedRun()
        #expect(rig.log.calls == calls)
    }

    @Test func dozensOfGapsAreMergedSoNoListenReplaysAnotherOnesStretch() {
        // A 40-minute song with 60 gaps, about half of them 10 to 24 s from the one before, which the listens' own
        // 12 s run-ups and tails would overlap.
        var generator = SeededGenerator(seed: 5)
        let duration = 2_400.0
        var gaps: [SongSpan] = []
        var at = 20.0
        while gaps.count < 60 {
            let length = Double.random(in: 3.5...12, using: &generator)
            gaps.append(SongSpan(at, at + length))
            at += length + (gaps.count.isMultiple(of: 2) ? Double.random(in: 10...24, using: &generator) : Double.random(in: 25...60, using: &generator))
        }
        #expect(gaps.last!.end < duration - 1)
        var melody = LearnedMelody(duration: duration)
        let frames = [MelodyFrame?](repeating: MelodyFrame(midi: 60, peak: 0.9), count: Int(duration * 100))
        melody.merge(frames, firstFrame: 0, keep: SongSpans.subtract([SongSpan(0, duration - 1)], gaps))
        #expect(melody.remaining().count == 60)

        let listens = TakeController.finishingListens(for: melody)
        #expect(listens.count < 60 && listens.count > 20)
        // Every gap is in a listen, and no stretch is played by two of them.
        #expect(gaps.allSatisfy { gap in listens.filter { $0.start <= gap.start + 0.02 && gap.end - 0.02 <= $0.end }.count == 1 })
        let windows = listens.map { TakeController.listenWindow($0, duration: duration) }
        for (earlier, later) in zip(windows, windows.dropFirst()) {
            #expect(later.start >= earlier.stop, "\(earlier) overlaps \(later)")
        }
        let played = SongSpans.length(SongSpans.union(windows.map { SongSpan($0.start, $0.stop) }))
        #expect(abs(TakeController.listenSeconds(listens, duration: duration) - played) < 1e-6)
    }

    @Test func finishingListensRunUpAndTailAreLongEnoughToLineUp() {
        func window(_ start: Double, _ end: Double) -> [Double] {
            let found = TakeController.listenWindow(SongSpan(start, end), duration: 215)
            return [found.start, found.stop]
        }
        #expect(window(40, 70) == [28, 82])
        // Clamped at the start of the song and short of its end.
        #expect(window(5, 20) == [0, 32])
        #expect(window(150, 214) == [138, 214.7])
        #expect(window(0, 215) == [0, 214.7])
    }

    @Test func aRunWithNoLagItCanTrustSaysSoInTheTrace() async throws {
        let rig = ListenRig()
        await rig.show(rig.melody(unlearned: [SongSpan(100, 215)]))
        await rig.takes.startFullRun(from: 90)
        let anchor = await rig.anchor()
        // The take's own line is empty, so there is nothing to line up.
        rig.clock.now = anchor + 5
        await rig.takes.tick()
        rig.takes.requestStop()
        await rig.takes.tick()

        let aligned = rig.tapEvents().compactMap { event -> (Double?, Int, Double?)? in
            if case .aligned(_, let lag, let frames, let cents) = event { return (lag, frames, cents) }
            return nil
        }
        #expect(aligned.count == 1 && aligned[0].0 == nil && aligned[0].1 == 0 && aligned[0].2 == nil)
        #expect(rig.learner.learned.last?.alignment == 0)
    }
}
