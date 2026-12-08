import Foundation
import Testing

@testable import HighnoteCore

/// A take controller with the real learner, its extractor and release stubbed, on a song that is learned up to 100 s,
/// so a take from 90 s keeps its audio. The learner never really waits, so what it is about to do shows in its state.
@MainActor
struct RunEndRig {
    let clock = FakeClock()
    let log = CallLog()
    let player: FakePlayer
    let audio: FakeAudio
    let learner: MelodyLearner
    let takes: TakeController
    let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-runend-\(UUID().uuidString)")

    init() throws {
        let clock = clock
        player = FakePlayer(clock: clock, log: log, state: .paused)
        audio = FakeAudio(clock: clock, log: log)
        let store = SongHistoryStore(directory: directory, log: { _, _ in })
        learner = MelodyLearner(
            store: store, downloader: ModelDownloader(directory: directory), extract: { _, _ in [] },
            releaseSeparator: {}, idleSleep: { _ in try? await Task.sleep(for: .seconds(3_600)) }, log: { _, _ in })
        takes = TakeController(
            player: player, audio: audio, lyrics: FakeLyrics(), learner: learner, now: { clock.now },
            sleep: { clock.sleep($0) })
        var melody = LearnedMelody(duration: 215)
        melody.merge(
            [MelodyFrame?](repeating: MelodyFrame(midi: 60, peak: 0.9), count: 10_000), firstFrame: 0,
            keep: [SongSpan(0, 100)])
        try store.saveMelody(melody, track: player.track!)
    }

    /// Anchors the run on a tap segment that starts just after `play`, heard from 50 ms in. Returns the anchor.
    func anchor() async -> Double {
        let anchor = player.lastPlayHost + 0.012
        audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 1_000, leadingZeroSeconds: 0.003)
        audio.captureTimes = CaptureTimes(
            armedFrom: anchor, firstSound: anchor + 0.05, end: anchor + 1_000, silenceFrom: nil, sealed: false)
        clock.now = anchor + 0.2
        await takes.tick()
        return anchor
    }

    func tidy() { try? FileManager.default.removeItem(at: directory) }
}

enum EarlyEnd: CaseIterable, CustomTestStringConvertible {
    case micDenied, seekFails, playFails, stopWhileSeeking, stopWhenTheTapOpens
    case stopBeforeAnchoring, stopSoonAfterAnchoring, quitSoonAfterAnchoring, trackChangesSoonAfterAnchoring

    var testDescription: String { "\(self)" }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct TakeControllerRunEndTests {
    /// Every way a run can end before it has anything to learn gives back what it took: the tap and its audio, the
    /// yield flag, and the learner's models, which are let go after a short idle.
    @Test(arguments: EarlyEnd.allCases)
    func aRunThatEndsWithNothingToLearnGivesEverythingBack(end: EarlyEnd) async throws {
        let rig = try RunEndRig()
        defer { rig.tidy() }
        #expect(!rig.learner.idleReleasePending)
        switch end {
        case .micDenied: rig.audio.startError = TakeProblem.micUnavailable("denied")
        case .seekFails: rig.player.seekError = .failed(-1)
        case .playFails: rig.player.playError = .failed(-1712)
        case .stopWhileSeeking: rig.player.onSeek = { [takes = rig.takes] in takes.requestStop() }
        case .stopWhenTheTapOpens: rig.audio.onStart = { [takes = rig.takes] in takes.requestStop() }
        default: break
        }

        await rig.takes.startFullRun(from: 90)
        switch end {
        case .stopBeforeAnchoring:
            #expect(rig.takes.phase == .running && rig.audio.capturing)
            rig.takes.requestStop()
            await rig.takes.tick()
        case .stopSoonAfterAnchoring, .quitSoonAfterAnchoring, .trackChangesSoonAfterAnchoring:
            #expect(rig.takes.phase == .running && rig.audio.capturing)
            let anchor = await rig.anchor()
            if end == .stopSoonAfterAnchoring {
                rig.clock.now = anchor + 0.5
                rig.takes.requestStop()
                await rig.takes.tick()
            } else if end == .quitSoonAfterAnchoring {
                rig.clock.now = anchor + 0.5
                await rig.takes.stopNow()
            } else {
                rig.player.track = TrackInfo(
                    title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")
                rig.clock.now = anchor + 1.5
                await rig.takes.tick()
            }
        default:
            #expect(rig.takes.phase == .idle)
        }

        #expect(rig.takes.phase == .idle && rig.takes.purpose == nil)
        #expect(!rig.audio.listening && rig.audio.liveCapture == nil)
        #expect(!rig.learner.worker.isYielding)
        #expect(!rig.learner.isBusy && rig.learner.idleReleasePending)
        // Music plays on only when the person skipped to another song, which was their choice.
        #expect(rig.player.state == (end == .trackChangesSoonAfterAnchoring ? .playing : .paused))
    }

    @Test func aRunThatHandsOverAudioLeavesTheReleaseToTheLearner() async throws {
        let rig = try RunEndRig()
        defer { rig.tidy() }
        await rig.takes.startFullRun(from: 90)
        let anchor = await rig.anchor()
        rig.clock.now = anchor + 40
        await rig.takes.tick()
        rig.takes.requestStop()
        await rig.takes.tick()
        // The take heard from 100 s to 130 s that isn't learned yet, so the learner has work and nothing is released.
        #expect(rig.takes.phase == .idle && rig.learner.pendingJobs == 1 && !rig.learner.idleReleasePending)
        await rig.learner.waitUntilIdle()
        #expect(!rig.learner.isBusy && rig.learner.idleReleasePending)
    }
}
