import Foundation
import Testing

@testable import HighnoteCore

/// Holds readings loads until the test lets them go, and says which takes were asked for.
actor LoadGate {
    private(set) var entered: [UUID] = []
    private var isOpen = false
    private var holding: [CheckedContinuation<Void, Never>] = []
    private var watching: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func pass(_ take: UUID) async {
        entered.append(take)
        let ready = watching.filter { entered.count >= $0.count }
        watching.removeAll { entered.count >= $0.count }
        for watcher in ready { watcher.continuation.resume() }
        if !isOpen { await withCheckedContinuation { holding.append($0) } }
    }

    /// Returns once `count` loads have begun.
    func waitForLoads(_ count: Int) async {
        if entered.count >= count { return }
        await withCheckedContinuation { watching.append((count, $0)) }
    }

    func open() {
        isOpen = true
        for waiter in holding { waiter.resume() }
        holding = []
    }
}

@MainActor
@Suite struct TakeControllerRegradePassTests {
    private let scratch = FileManager.default.temporaryDirectory.appending(path: "highnote-pass-\(UUID().uuidString)")

    /// Sings `seconds` of the song from `start`, perfectly, and stops. From 28 s for 20 s that grades part 2, which is 30
    /// to 45 s, against what the rig's melody says.
    private func sing(_ rig: ListenRig, from start: Double = 28, seconds: Double = 20) async {
        await rig.takes.startFullRun(from: start)
        let anchor = rig.feedTake(shift: 0, seconds: seconds + 20)
        _ = await rig.anchor()
        await rig.endTake(anchor: anchor, seconds: seconds)
    }

    private func results(_ history: SongHistory?, part: Int) -> [MelodySource] {
        (history?.takes ?? []).compactMap { $0.results.first { $0.section == part }?.melody }
    }

    /// A rig whose song has part 2 unlearned, with two takes that sang it graded against the mix and a third one after
    /// them, whose readings the controller still holds.
    private func rigWithThreeMixTakes(_ store: SongHistoryStore) async throws -> ListenRig {
        let rig = ListenRig(store: store)
        await rig.show(rig.melody(unlearned: [SongSpan(30, 45)]))
        for _ in 0..<3 { await sing(rig) }
        #expect(results(rig.takes.history, part: 2) == [.mix, .mix, .mix])
        return rig
    }

    @Test func aPassThatFinishesAfterARunBeganChangesNothingUntilTheRunIsOver() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = try await rigWithThreeMixTakes(store)
        let gate = LoadGate()
        rig.takes.tracksLoader = { [store] take, track in
            await gate.pass(take)
            return store.loadTracks(take: take, track: track)
        }

        // The melody covers part 2 now, and the pass starts reading the takes' readings.
        let full = rig.melody(unlearned: [])
        rig.learner.loads[rig.track.storageID] = .found(full)
        rig.learner.onLearned?(rig.track, full, [SongSpan(30, 45)])
        await gate.waitForLoads(1)

        // A run begins while the first take's readings are loading.
        await rig.takes.startFullRun(from: 100)
        #expect(rig.takes.phase == .running)
        await gate.open()
        await rig.takes.waitForRegrade()
        // Nothing was published, and nothing was written, while the run goes on.
        #expect(results(rig.takes.history, part: 2) == [.mix, .mix, .mix])
        #expect(results(store.load(rig.track), part: 2) == [.mix, .mix, .mix])

        // When the run is over the regrade is done again, and every take is graded against the melody.
        let anchor = rig.feedTake(shift: 0, seconds: 10)
        _ = await rig.anchor()
        await rig.endTake(anchor: anchor, seconds: 6)
        await rig.takes.waitForRegrade()
        #expect(results(rig.takes.history, part: 2).prefix(3) == [.learned, .learned, .learned])
        #expect(results(store.load(rig.track), part: 2).prefix(3) == [.learned, .learned, .learned])
    }

    @Test func aRunThatBeginsStopsARegradeFromReadingTheRestOfTheTakes() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = try await rigWithThreeMixTakes(store)
        let takeIDs = try #require(rig.takes.history?.takes.map(\.id))
        let gate = LoadGate()
        rig.takes.tracksLoader = { [store] take, track in
            await gate.pass(take)
            return store.loadTracks(take: take, track: track)
        }
        let full = rig.melody(unlearned: [])
        rig.learner.loads[rig.track.storageID] = .found(full)
        rig.learner.onLearned?(rig.track, full, [SongSpan(30, 45)])
        await gate.waitForLoads(1)

        // The first of the older takes is being read when a run begins. The second isn't read until the run is over.
        await rig.takes.startFullRun(from: 100)
        await gate.open()
        await rig.takes.waitForRegrade()
        #expect(await gate.entered == [takeIDs[0]])

        let anchor = rig.feedTake(shift: 0, seconds: 10)
        _ = await rig.anchor()
        await rig.endTake(anchor: anchor, seconds: 6)
        await rig.takes.waitForRegrade()
        #expect(await gate.entered == [takeIDs[0], takeIDs[0], takeIDs[1], takeIDs[2]])
        #expect(results(rig.takes.history, part: 2).prefix(3) == [.learned, .learned, .learned])
    }

    @Test func aSongChangeInTheMiddleOfAPassKeepsItsResultsFromTheNewSong() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = try await rigWithThreeMixTakes(store)
        let song = rig.track
        let other = TrackInfo(
            title: "Other Song", artist: "Another Band", album: "", duration: 215, persistentID: "4F54484552")
        // The other song's history is a copy of this one's, takes and all, so the take IDs are the same in both.
        var copy = try #require(rig.takes.history)
        copy.track = other
        try store.save(copy)

        let gate = LoadGate()
        rig.takes.tracksLoader = { [store] take, track in
            await gate.pass(take)
            return store.loadTracks(take: take, track: track)
        }
        let full = rig.melody(unlearned: [])
        rig.learner.loads[song.storageID] = .found(full)
        rig.learner.onLearned?(song, full, [SongSpan(30, 45)])
        await gate.waitForLoads(1)

        // Music moves to the other song while the readings load.
        rig.player.track = other
        await rig.takes.refreshIdle()
        #expect(rig.takes.history?.track.storageID == other.storageID)
        await gate.open()
        await rig.takes.waitForRegrade()
        // The other song's results stay what they were, on screen and on disk, and so do this song's on disk.
        #expect(rig.takes.history?.track.storageID == other.storageID)
        #expect(results(rig.takes.history, part: 2) == [.mix, .mix, .mix])
        #expect(results(store.load(other), part: 2) == [.mix, .mix, .mix])
        #expect(results(store.load(song), part: 2) == [.mix, .mix, .mix])

        // Back on this song, the regrade runs again and grades it.
        rig.player.track = song
        await rig.takes.refreshIdle()
        await rig.takes.waitForRegrade()
        #expect(rig.takes.history?.track.storageID == song.storageID)
        #expect(results(rig.takes.history, part: 2) == [.learned, .learned, .learned])
        #expect(results(store.load(song), part: 2) == [.learned, .learned, .learned])
        #expect(results(store.load(other), part: 2) == [.mix, .mix, .mix])
    }

    @Test func aRetrysBannerFollowsTheRegrade() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.show(rig.melody(unlearned: [SongSpan(30, 45)]))
        await rig.takes.startFullRun()
        var anchor = rig.feedTake(shift: 0, seconds: 90)
        _ = await rig.anchor()
        await rig.endTake(anchor: anchor, seconds: 80)
        let full = try #require(rig.takes.history?.takes.last)
        #expect(full.results.first { $0.section == 2 }?.melody == .mix)
        #expect(full.results.first { $0.section == 1 }?.melody == .learned)

        rig.clock.now += 30
        await rig.takes.retry(section: 2)
        #expect(rig.takes.phase == .running)
        // The part is unlearned, but the 3 s run-up before it and the tail after it are learned, so the lane draws them.
        let range = try #require(rig.takes.upcoming?.songRange)
        #expect(abs(range.lowerBound - 27.02) < 1e-9 && range.upperBound > 45.6 && range.upperBound < 46)
        anchor = rig.feedTake(shift: 0, seconds: 25)
        _ = await rig.anchor()
        await rig.playOut(from: anchor)
        let before = try #require(rig.takes.lastComparison)
        let retry = try #require(rig.takes.history?.takes.last?.id)
        #expect(before.previousTake == full.id && before.latestTake == retry)

        // The melody learns the part, and both takes' results for it are graded again.
        let learnedAll = rig.melody(unlearned: [])
        rig.learner.onLearned?(rig.track, learnedAll, [SongSpan(30, 45)])
        await rig.takes.waitForRegrade()
        let history = try #require(rig.takes.history)
        #expect(history.takes.allSatisfy { $0.results.allSatisfy { $0.melody == .learned } })
        let after = try #require(rig.takes.lastComparison)
        #expect(after == history.comparison(section: 2))
        #expect(after.latestTake == retry && after.previousTake == full.id)
        #expect(after != before)
        let saved = try #require(store.load(rig.track))
        #expect(saved.takes.map(\.results) == history.takes.map(\.results))
    }

    @Test func aPartKeepsSayingItIsBeingCheckedUntilTheRegradePublishes() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.show(rig.melody(unlearned: [SongSpan(30, 45), SongSpan(100, 120)]))
        await sing(rig, from: 0, seconds: 80)
        let song = rig.track
        let report = try #require(rig.takes.report)
        #expect(report.rows[2].melody == .mix && report.rows[1].melody == .learned)

        // The learner has excerpts waiting for the part: only that part says so.
        rig.learner.progressBySong[song.storageID] = LearningProgress(
            storageID: song.storageID, fraction: 0.4, fromTake: true, pending: [SongSpan(30, 45)])
        #expect(rig.takes.partsCheckingCleanMelody(in: report) == [2])

        // The learner finishes and its progress goes. The melody covers the part, and the regrade hasn't published.
        rig.learner.progressBySong = [:]
        let full = rig.melody(unlearned: [SongSpan(100, 120)])
        rig.learner.loads[song.storageID] = .found(full)
        rig.learner.onLearned?(song, full, [SongSpan(30, 45)])
        #expect(rig.takes.partsCheckingCleanMelody(in: report) == [2])

        // Once it has, the part is graded against the melody and nothing is being checked.
        await rig.takes.waitForRegrade()
        let regraded = try #require(rig.takes.report)
        #expect(regraded.rows[2].melody == .learned)
        #expect(rig.takes.partsCheckingCleanMelody(in: regraded).isEmpty)
    }

    @Test func aPartTheRegradeCouldntGradeStopsSayingItIsBeingChecked() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.show(rig.melody(unlearned: [SongSpan(30, 45)]))
        await sing(rig)
        await sing(rig)
        let song = rig.track
        // The second take's readings are gone, and a later take that doesn't sing the part is the one the controller holds.
        let second = try #require(rig.takes.history?.takes.last?.id)
        try FileManager.default.removeItem(
            at: scratch.appending(path: song.storageID).appending(path: "takes").appending(path: "\(second.uuidString).json"))
        await sing(rig, from: 100, seconds: 10)
        let report = try #require(rig.takes.report)
        #expect(report.rows[2].take == second && report.rows[2].melody == .mix)

        // The melody covers the part. The first take's result is graded again, and the second's can't be.
        let full = rig.melody(unlearned: [])
        rig.learner.loads[song.storageID] = .found(full)
        rig.learner.onLearned?(song, full, [SongSpan(30, 45)])
        #expect(rig.takes.partsCheckingCleanMelody(in: report) == [2])
        await rig.takes.waitForRegrade()
        let after = try #require(rig.takes.report)
        #expect(after.rows[2].take == second && after.rows[2].melody == .mix)
        #expect(rig.takes.partsCheckingCleanMelody(in: after).isEmpty)
        #expect(results(rig.takes.history, part: 2) == [.learned, .mix])
    }

    @Test(arguments: [false, true])
    func aRunThatFailsToStartLeavesTheCancelledRegradeToBeFinished(gateOpensDuringTheStart: Bool) async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = try await rigWithThreeMixTakes(store)
        let gate = LoadGate()
        rig.takes.tracksLoader = { [store] take, track in
            await gate.pass(take)
            return store.loadTracks(take: take, track: track)
        }
        let full = rig.melody(unlearned: [])
        rig.learner.loads[rig.track.storageID] = .found(full)
        rig.learner.onLearned?(rig.track, full, [SongSpan(30, 45)])
        await gate.waitForLoads(1)

        // A run begins and can't get Music's status, which cancels the regrade that is reading the first take.
        rig.player.statusError = .notRunning
        if gateOpensDuringTheStart {
            // The regrade comes back while the run is still starting, and the run fails afterward.
            let hold = LoadGate()
            rig.player.beforeStatus = { await hold.pass(UUID()) }
            let starting = Task { @MainActor [takes = rig.takes] in await takes.startFullRun() }
            await hold.waitForLoads(1)
            #expect(rig.takes.phase != .idle)
            await gate.open()
            await rig.takes.waitForRegrade()
            await hold.open()
            await starting.value
        } else {
            // The run has failed already when the regrade comes back.
            await rig.takes.startFullRun()
            await gate.open()
        }
        #expect(rig.takes.phase == .idle && rig.takes.problem == .musicNotRunning)
        await rig.takes.waitForRegrade()
        #expect(results(rig.takes.history, part: 2) == [.learned, .learned, .learned])
        #expect(results(store.load(rig.track), part: 2) == [.learned, .learned, .learned])
    }

    @Test func aRetrySaysItUsedTheLiveLineOnlyForItsOwnPart() async throws {
        let rig = ListenRig(learner: FakeLearner(canLearn: false))
        await rig.show(rig.melody(unlearned: [SongSpan(105, 120)]))
        await rig.takes.startFullRun()
        let anchor = rig.feedTake(shift: 0, seconds: 40)
        _ = await rig.anchor()
        await rig.endTake(anchor: anchor, seconds: 20)
        let sections = try #require(rig.takes.history?.sections)
        #expect(sections[6].start == 90 && sections[6].end == 105 && sections[7].start == 105)

        // Part 6 is learned, though the 0.76 s tail of its retry reaches into what isn't. Part 7 isn't learned.
        await rig.takes.retry(section: 6)
        #expect(rig.takes.phase == .running && !rig.takes.usesLiveLine)
        rig.takes.requestStop()
        await rig.takes.tick()
        await rig.takes.retry(section: 7)
        #expect(rig.takes.phase == .running && rig.takes.usesLiveLine)
    }
}
