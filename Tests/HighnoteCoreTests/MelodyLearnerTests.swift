import Foundation
import Synchronization
import Testing

@testable import HighnoteCore

/// What the stub extractor was asked, from the worker queue.
private final class Calls: Sendable {
    private let state = Mutex<[(start: Double, seconds: Double)]>([])

    func add(start: Double, seconds: Double) { state.withLock { $0.append((start, seconds)) } }
    var all: [(start: Double, seconds: Double)] { state.withLock { $0 } }
}

private final class Counter: Sendable {
    private let state = Mutex(0)

    func add() { state.withLock { $0 += 1 } }
    var value: Int { state.withLock { $0 } }
}

@MainActor
private final class Rig {
    /// A low rate keeps the capture quick to fill. The stub never looks at the audio, and 8 kHz still puts a frame
    /// within a tenth of a cent of where it belongs.
    static let rate = 8_000.0
    static let track = TrackInfo(
        title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 180,
        persistentID: "4C414E5445524E33")

    let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-learner-\(UUID().uuidString)")
    let calls = Calls()
    let releases = Counter()
    let learner: MelodyLearner
    let store: SongHistoryStore
    let capture: TapCapture
    let clock = SongClock(anchorTapHost: 500, anchorSong: 0)

    /// `onExtract` runs on the worker queue when the stub is entered, with the number of the call. `idleSleep` is how
    /// the learner waits before it releases the vocal model, which by default is never.
    init(
        onExtract: (@Sendable (Int) -> Void)? = nil,
        idleSleep: @escaping @Sendable (Double) async -> Void = { _ in try? await Task.sleep(for: .seconds(3_600)) },
        releaseSeparator: (@Sendable () -> Void)? = nil
    ) throws {
        let directory = directory
        store = SongHistoryStore(directory: directory, log: { _, _ in })
        let calls = calls
        let releases = releases
        // The extractor of a perfect world: it reads the melody the test set into the audio, at the middle of each
        // 10 ms frame so that no frame sits on a note change.
        learner = MelodyLearner(
            store: store, downloader: ModelDownloader(directory: directory),
            extract: { audio, _ in
                calls.add(start: audio.startSong, seconds: Double(audio.left.count) / audio.rate)
                onExtract?(calls.all.count)
                let count = Int((Double(audio.left.count) / audio.rate * 100).rounded())
                return (0..<count).map { i in
                    MelodyFrame(midi: testMelody(audio.startSong + Double(i) * 0.01 + 0.005), peak: 0.9)
                }
            },
            releaseSeparator: {
                releases.add()
                releaseSeparator?()
            }, releaseDelay: 0.1, idleSleep: idleSleep, log: { _, _ in })
        capture = try Self.filledCapture()
    }

    /// 180 s of stereo audio, which the stub never looks at, from host time 500.
    static func filledCapture() throws -> TapCapture {
        let capture = try #require(TapCapture(sampleRate: rate))
        capture.arm(fromHost: 500)
        let chunk = [Float](repeating: 0.1, count: 4_096 * 2)
        var written = 0
        let total = Int(180 * rate)
        while written < total {
            let frames = min(4_096, total - written)
            chunk.withUnsafeBufferPointer {
                capture.appendStereo($0, frames: frames, hostTime: 500 + Double(written) / rate, restarted: false)
            }
            written += frames
        }
        return capture
    }

    func heard(until end: Double) -> HeardAudio {
        HeardAudio(capture: capture, clock: clock, usable: SongSpan(0, end))
    }

    /// Returns once nothing is waiting or running.
    func settle() async {
        await learner.waitUntilIdle()
    }

    func tidy() { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
@Suite(.timeLimit(.minutes(2))) struct MelodyLearnerTests {
    @Test func aFirstListenLearnsAsItGoesThenFinishes() async throws {
        let rig = try Rig()
        defer { rig.tidy() }
        var learnedSpans: [SongSpan] = []
        rig.learner.onLearned = { _, _, added in learnedSpans += added }
        let track = Rig.track

        // The usable span grows by a second at a time, as a listen goes on.
        for end in stride(from: 1.0, through: 180.0, by: 1.0) {
            rig.learner.learnSoFar(rig.heard(until: end), track: track)
            if end == 61 {
                // The first excerpt can't change any more, so it is already on its way.
                await rig.settle()
                #expect(rig.calls.all.count == 1)
            }
        }
        await rig.settle()
        // Three excerpts are complete by 180 s. The last one grows with the audio, so it waits.
        #expect(rig.calls.all.count == 3)
        #expect(rig.learner.isBusy)

        rig.learner.learn(rig.heard(until: 180), toLearn: [SongSpan(0, 180)], track: track, alignment: 0, fromTake: false)
        await rig.settle()
        // The final call adds only the last excerpt.
        #expect(rig.calls.all.count == 4)
        #expect(!rig.learner.isBusy)

        let melody = try #require(rig.learner.cachedMelody(for: track))
        #expect(melody.learned == [SongSpan(0, 180)])
        #expect(SongSpans.length(learnedSpans) > 179.9)
        // Frame k carries the note the stub read at the middle of that frame, to within a cent. A frame that was
        // cut from the wrong place in the capture would be a time shift away.
        var worst = 0.0
        for k in 0..<18_000 {
            let frame = try #require(melody.frames[k], "frame \(k)")
            worst = max(worst, abs(frame.midi - testMelody(Double(k) * 0.01 + 0.005)) * 100)
        }
        #expect(worst < 1, "worst \(worst) cents")

        rig.learner.waitForSaves()
        guard case .found(let saved) = rig.store.readMelody(track) else {
            Issue.record("melody.json wasn't saved")
            return
        }
        #expect(saved.learned == [SongSpan(0, 180)])
    }

    @Test func alignmentPlacesFramesOnTheStoredGrid() async throws {
        let rig = try Rig()
        defer { rig.tidy() }
        let track = Rig.track
        // Stored song time = the run's song time + 0.043.
        rig.learner.learn(rig.heard(until: 100), toLearn: [SongSpan(0, 100)], track: track, alignment: 0.043, fromTake: true)
        await rig.settle()

        let melody = try #require(rig.learner.cachedMelody(for: track))
        // The run starts 43 ms before the stored song's first whole frame, so the learned stretch starts at frame 5.
        #expect(melody.learned == [SongSpan(0.05, 100)])
        var worst = 0.0
        for k in 6..<9_900 {
            let frame = try #require(melody.frames[k], "frame \(k)")
            worst = max(worst, abs(frame.midi - testMelody(Double(k) * 0.01 - 0.043 + 0.005)) * 100)
        }
        #expect(worst < 1, "worst \(worst) cents")
    }

    @Test func yieldingHoldsBetweenExcerpts() async throws {
        // The first excerpt waits inside the stub, on the worker's own queue, until the take has begun.
        let entered = AsyncStream<Void>.makeStream()
        let takeBegan = DispatchSemaphore(value: 0)
        let rig = try Rig(onExtract: { call in
            guard call == 1 else { return }
            entered.continuation.yield()
            takeBegan.wait()
        })
        defer { rig.tidy() }
        let track = Rig.track
        rig.learner.learn(rig.heard(until: 180), toLearn: [SongSpan(0, 180)], track: track, alignment: 0, fromTake: true)

        for await _ in entered.stream { break }
        rig.learner.setYielding(true)
        takeBegan.signal()

        // The second excerpt gets as far as the gate and waits there. Either that or entering the stub ends the wait.
        while rig.learner.worker.heldSteps == 0 && rig.calls.all.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(rig.calls.all.count == 1)

        rig.learner.setYielding(false)
        await rig.settle()
        #expect(rig.calls.all.count == 4)
        #expect(rig.learner.cachedMelody(for: track)?.learned == [SongSpan(0, 180)])
    }

    @Test func eachSongHasItsOwnProgressWhileExcerptsOfBothWait() async throws {
        // The second excerpt of the first song waits inside the stub, with the first one done and the other song's behind it.
        let entered = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let rig = try Rig(onExtract: { call in
            guard call == 2 else { return }
            entered.continuation.yield()
            release.wait()
        })
        defer { rig.tidy() }
        let other = TrackInfo(
            title: "Other Song", artist: "Another Band", album: "", duration: 120, persistentID: "4F54484533")
        rig.learner.learn(rig.heard(until: 180), toLearn: [SongSpan(0, 180)], track: Rig.track, alignment: 0, fromTake: true)
        rig.learner.learn(
            HeardAudio(capture: try Rig.filledCapture(), clock: rig.clock, usable: SongSpan(0, 100)),
            toLearn: [SongSpan(10, 90)], track: other, alignment: 0, fromTake: false)
        for await _ in entered.stream { break }

        // Each song reports its own share and its own stretches, whichever has the excerpt that is running.
        let first = try #require(rig.learner.progress(for: Rig.track.storageID))
        let second = try #require(rig.learner.progress(for: other.storageID))
        #expect(first.fromTake && !second.fromTake)
        #expect(first.fraction == 0.25 && second.fraction == 0)
        #expect(first.pending.first.map { $0.start > 50 } == true && first.pending.last?.end == 180)
        #expect(second.pending == [SongSpan(10, 90)])
        #expect(rig.learner.progress(for: "somebody else") == nil)

        release.signal()
        await rig.settle()
        #expect(rig.learner.progress(for: Rig.track.storageID) == nil && rig.learner.progress(for: other.storageID) == nil)
        #expect(rig.learner.cachedMelody(for: other)?.learned == [SongSpan(10, 90)])
    }

    @Test func theVocalModelIsWaitingToBeLetGoOnlyWhenNothingIsWaitingOrOpen() async throws {
        let rig = try Rig()
        defer { rig.tidy() }
        let track = Rig.track
        // A first listen has gaps between excerpts, and the model stays while the run is still handing in audio.
        for end in stride(from: 1.0, through: 90.0, by: 1.0) {
            rig.learner.learnSoFar(rig.heard(until: end), track: track)
        }
        await rig.settle()
        #expect(rig.calls.all.count == 1 && !rig.learner.idleReleasePending)

        // Closing the run leaves nothing to wait for.
        rig.learner.learn(rig.heard(until: 90), toLearn: [SongSpan(0, 90)], track: track, alignment: 0, fromTake: false)
        await rig.settle()
        #expect(rig.learner.idleReleasePending)

        // A new run before the wait is up keeps the model.
        rig.learner.prepare()
        #expect(!rig.learner.idleReleasePending)

        // A run that hands in nothing to learn closes at once, and the wait begins again.
        rig.learner.learn(rig.heard(until: 90), toLearn: [], track: track, alignment: 0, fromTake: false)
        #expect(rig.learner.idleReleasePending && !rig.learner.isBusy)
    }

    @Test func theVocalModelIsLetGoWhenTheIdleWaitEnds() async throws {
        let released = AsyncStream<Void>.makeStream()
        let rig = try Rig(idleSleep: { _ in }, releaseSeparator: { released.continuation.yield() })
        defer { rig.tidy() }
        rig.learner.prepare()
        rig.learner.runEnded()
        for await _ in released.stream { break }
        #expect(rig.releases.value == 1 && !rig.learner.idleReleasePending)
    }

    @Test func aRunThatEndsWithNothingSchedulesTheRelease() async throws {
        let rig = try Rig()
        defer { rig.tidy() }
        rig.learner.prepare()
        #expect(!rig.learner.idleReleasePending)
        rig.learner.runEnded()
        #expect(rig.learner.idleReleasePending)
        // Nothing is released while an excerpt is waiting.
        rig.learner.learn(
            rig.heard(until: 180), toLearn: [SongSpan(0, 180)], track: Rig.track, alignment: 0, fromTake: true)
        #expect(!rig.learner.idleReleasePending)
        rig.learner.runEnded()
        #expect(!rig.learner.idleReleasePending)
        await rig.settle()
        #expect(rig.learner.idleReleasePending)
    }

    @Test func aLearnerThatCantLearnStillClosesTheRunsItHolds() async throws {
        let rig = try Rig()
        defer { rig.tidy() }
        let track = Rig.track
        // A first listen is under way, with its run open and nothing ready yet.
        rig.learner.learnSoFar(rig.heard(until: 30), track: track)
        #expect(rig.learner.isBusy)

        // The model fails to load. The listen's last call still closes the run and lets go of its capture.
        rig.learner.loadFailed(7)
        #expect(!rig.learner.canLearn)
        rig.learner.learn(rig.heard(until: 180), toLearn: [SongSpan(0, 180)], track: track, alignment: 0, fromTake: false)
        #expect(!rig.learner.isBusy && rig.calls.all.isEmpty && rig.learner.idleReleasePending)

        // With no run to close, a learner that can't learn still lets the models go.
        rig.learner.prepare()
        #expect(!rig.learner.idleReleasePending)
        rig.learner.learn(HeardAudio(capture: nil, clock: rig.clock, usable: SongSpan(0, 0)), toLearn: [], track: track, alignment: 0, fromTake: false)
        #expect(rig.learner.idleReleasePending)
    }

    @Test func aFailedExcerptStaysUnlearnedAndTheNextOneGoesOn() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-learner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let attempts = Mutex(0)
        let learner = MelodyLearner(
            store: SongHistoryStore(directory: directory, log: { _, _ in }),
            downloader: ModelDownloader(directory: directory),
            extract: { audio, _ in
                // The model answers with numbers that aren't for the second excerpt.
                if attempts.withLock({ $0 += 1; return $0 }) == 2 { throw MelodyExtractorError.nonFiniteOutput }
                let count = Int((Double(audio.left.count) / audio.rate * 100).rounded())
                return [MelodyFrame?](repeating: MelodyFrame(midi: 60, peak: 0.9), count: count)
            }, idleSleep: { _ in try? await Task.sleep(for: .seconds(3_600)) }, log: { _, _ in })
        let rig = try Rig()
        defer { rig.tidy() }
        let track = Rig.track

        learner.learn(rig.heard(until: 180), toLearn: [SongSpan(0, 180)], track: track, alignment: 0, fromTake: true)
        await learner.waitUntilIdle()

        let melody = try #require(learner.cachedMelody(for: track))
        #expect(attempts.withLock { $0 } == 4)
        // The second excerpt of four keeps 57.5 to 112.5, and nothing else covers it.
        #expect(!melody.covers(SongSpan(60, 110)))
        #expect(melody.covers(SongSpan(0, 55)) && melody.covers(SongSpan(117, 180)))
        #expect(melody.remaining().contains { $0.start < 60 && $0.end > 110 })
    }
}
