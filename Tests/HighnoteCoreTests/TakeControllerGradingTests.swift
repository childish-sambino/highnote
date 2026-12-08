import Foundation
import Testing

@testable import HighnoteCore

/// Feeds the fake audio a take that starts where the player landed. A reading at the take's song time `s` carries the
/// note of the stored song at `s + shift`, so the take's alignment with a melody that holds `testMelody` is `shift`.
/// The song's line has 100 readings a second and the singer 187.5, placed in host time through the fake's latencies.
/// With `drone`, the take's own line holds one note throughout, which no lag can be found from. Returns the anchor.
@MainActor
private func feedTake(_ rig: ListenRig, shift: Double, seconds: Double, drone: Bool = false) -> Double {
    let landed = rig.player.position
    let anchor = rig.player.lastPlayHost + 0.012
    rig.audio.target = (0..<Int(seconds * 100)).map {
        PitchPoint(time: anchor + Double($0) * 0.01, midi: drone ? 60 : testMelody(landed + Double($0) * 0.01 + shift))
    }
    rig.audio.singer = (0..<Int(seconds * 187.5)).map {
        PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: testMelody(landed + Double($0) / 187.5 + shift))
    }
    return anchor
}

/// Runs the take to `seconds` after its anchor, then stops it.
@MainActor
private func finishTake(_ rig: ListenRig, anchor: Double, seconds: Double) async {
    rig.clock.now = anchor + seconds
    await rig.takes.tick()
    rig.takes.requestStop()
    await rig.takes.tick()
}

/// What a store holds for the song is what is on screen. Dates are saved to the second, so the takes are compared by what
/// they say about the parts.
private func expectSaved(_ store: SongHistoryStore, _ track: TrackInfo, matches shown: SongHistory) throws {
    let saved = try #require(store.load(track))
    #expect(saved.sections == shown.sections)
    #expect(saved.takes.map(\.id) == shown.takes.map(\.id))
    #expect(saved.takes.map(\.results) == shown.takes.map(\.results))
    #expect(saved.takes.map(\.alignment) == shown.takes.map(\.alignment))
}

@MainActor
@Suite struct TakeControllerGradingTests {
    private let scratch = FileManager.default.temporaryDirectory.appending(path: "highnote-grading-\(UUID().uuidString)")

    @Test func aTakeIsGradedAgainstTheLearnedLineThroughItsAlignment() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun()
        #expect(rig.takes.purpose == .take(.fullRun(from: 0)))
        // The take's notes land 40 ms late, so its song time is 40 ms behind the melody's.
        let anchor = feedTake(rig, shift: -0.04, seconds: 90)
        _ = await rig.anchor()
        await finishTake(rig, anchor: anchor, seconds: 80.2)

        let history = try #require(rig.takes.history)
        let summary = try #require(history.takes.last)
        #expect(abs(try #require(summary.alignment) + 0.04) < 0.002, "\(String(describing: summary.alignment))")
        for index in 0..<5 {
            let row = history.rows()[index]
            guard case .graded(let grade) = row.outcome else {
                Issue.record("part \(index) wasn't graded: \(row.outcome)")
                continue
            }
            #expect(grade.level == .spotOn && grade.inTune >= 0.98, "part \(index): \(grade.inTune)")
            #expect(row.melody == .learned)
        }
        // The parts the take didn't reach have no result, and what is saved is what is on screen.
        #expect(history.rows()[7].outcome == .notSung)
        try expectSaved(store, rig.track, matches: history)
    }

    @Test func aTakeWithNoLagItCanTrustIsGradedOnTheClockAndSaysSo() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.show(rig.melody(unlearned: []))
        await rig.takes.startFullRun()
        // The take's own line is one held note, so nothing can line it up. The singer is exactly on the song.
        let anchor = feedTake(rig, shift: 0, seconds: 90, drone: true)
        _ = await rig.anchor()
        await finishTake(rig, anchor: anchor, seconds: 80.2)

        let history = try #require(rig.takes.history)
        let summary = try #require(history.takes.last)
        // It is graded against the melody as the song's clock placed it, and the take keeps no alignment to say so.
        #expect(summary.alignment == nil)
        #expect(summary.results.count == 5 && summary.results.allSatisfy { $0.melody == .learned })
        guard case .graded(let grade) = history.rows()[2].outcome else {
            Issue.record("part 2 wasn't graded")
            return
        }
        #expect(grade.inTune >= 0.98)
        let aligned = rig.tapEvents().compactMap { event -> (Double?, Double?)? in
            if case .aligned(_, let lag, _, let cents) = event { return (lag, cents) }
            return nil
        }
        #expect(aligned.count == 1 && aligned[0].0 == nil && aligned[0].1 == nil)
        #expect(rig.learner.learned.isEmpty)
    }

    @Test func aSingNowTakeIsRegradedWhenItsAudioIsLearned() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        await rig.takes.startFullRun()
        let listen = await rig.anchor()
        rig.clock.now = listen + 4
        await rig.takes.tick()
        rig.takes.singNowInstead()
        rig.clock.now = listen + 4.2
        await rig.takes.tick()
        await rig.takes.startNextQueuedRun()
        #expect(rig.takes.purpose == .take(.fullRun(from: 0)))

        // The take's notes land 25 ms early against what will be learned.
        let anchor = feedTake(rig, shift: 0.025, seconds: 90)
        _ = await rig.anchor()
        await finishTake(rig, anchor: anchor, seconds: 80.2)

        // Nothing was learned, so the take is graded against its own line on the mix, and all of it is left to learn.
        let usable = try #require(rig.learner.learned.last).heard.usable
        #expect(rig.learner.learned.last?.toLearn == [usable] && rig.learner.learned.last?.fromTake == true)
        let graded = try #require(rig.takes.history)
        #expect(graded.takes.last?.alignment == nil)
        #expect(graded.rows().prefix(5).allSatisfy { $0.melody == .mix && $0.outcome != .notSung })
        let report = try #require(rig.takes.report)
        #expect(report.rows.prefix(5).allSatisfy { $0.melody == .mix })

        // The learner finishes with the song, and the take is graded again against it.
        let melody = rig.melody(unlearned: [])
        rig.learner.onLearned?(rig.track, melody, [SongSpan(0, usable.end)])
        await rig.takes.waitForRegrade()
        let regraded = try #require(rig.takes.history)
        #expect(regraded.rows().prefix(5).allSatisfy { $0.melody == .learned })
        #expect(abs(try #require(regraded.takes.last?.alignment) - 0.025) < 0.002)
        #expect(regraded.takes.count == 1 && regraded.takes[0].id == graded.takes[0].id)
        #expect(rig.takes.report?.rows.prefix(5).allSatisfy { $0.melody == .learned } == true)
        // What was saved is the regraded history.
        try expectSaved(store, rig.track, matches: regraded)
    }

    @Test func aHistoryThatCantBeOpenedIsRegradedOnScreenAndLeftAloneOnDisk() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        let rig = ListenRig(store: store)
        try store.save(SongHistory(track: rig.track, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 215)))
        let file = scratch.appending(path: rig.track.storageID).appending(path: "history.json")
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }

        await rig.show(rig.melody(unlearned: [SongSpan(61, 214)]))
        await rig.takes.startFullRun()
        let anchor = feedTake(rig, shift: 0, seconds: 90)
        _ = await rig.anchor()
        await finishTake(rig, anchor: anchor, seconds: 80.2)
        #expect(rig.takes.lastTakeNotSaved)

        // The rest of the song is learned. The part at 60 to 75 s, which was graded against the mix, is graded again
        // on screen, and nothing is written.
        let before = try #require(rig.takes.history)
        #expect(before.rows().prefix(4).allSatisfy { $0.melody == .learned } && before.rows()[4].melody == .mix)
        rig.learner.onLearned?(rig.track, rig.melody(unlearned: []), [SongSpan(61, 214)])
        await rig.takes.waitForRegrade()
        let after = try #require(rig.takes.history)
        #expect(after.rows().prefix(5).allSatisfy { $0.melody == .learned })
        #expect(after.takes.count == 1)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["history.json"])
    }
}
