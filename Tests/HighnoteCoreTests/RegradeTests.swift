import Foundation
import Testing

@testable import HighnoteCore

private let lantern = TrackInfo(
    title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 215,
    persistentID: "4C414E5445524E31")

private func graded(_ inTune: Double) -> SectionOutcome {
    .graded(
        SectionGrade(
            inTune: inTune, close: min(1, inTune + 0.2), medianCents: -12, coverage: 0.8, pairs: 400,
            level: inTune >= 0.7 ? .spotOn : inTune >= 0.5 ? .close : inTune >= 0.3 ? .gettingThere : .workOnIt))
}

/// A whole-second date, since the file stores dates to the second.
private func date(_ offset: Int) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000 + Double(offset) * 60)
}

/// The readings of a take whose song time is `shift` behind the melody's: each carries the note the melody holds
/// `shift` seconds after it, from `start` to `end`.
private func tracks(from start: Double, to end: Double, shift: Double) -> TakeTracks {
    TakeTracks(
        singer: (0..<Int((end - start) * 187.5)).map {
            SongPoint(song: start + Double($0) / 187.5, midi: testMelody(start + Double($0) / 187.5 + shift))
        },
        target: (0..<Int((end - start) * 100)).map {
            SongPoint(song: start + Double($0) * 0.01, midi: testMelody(start + Double($0) * 0.01 + shift))
        })
}

/// The song's whole melody, as `testMelody`.
private func fullMelody() -> LearnedMelody {
    var melody = LearnedMelody(duration: lantern.duration)
    let frames = (0..<Int(lantern.duration * 100)).map { k in
        MelodyFrame(midi: testMelody(Double(k) * 0.01), peak: 0.9) as MelodyFrame?
    }
    melody.merge(frames, firstFrame: 0, keep: [SongSpan(0, lantern.duration - 1)])
    return melody
}

private let sections = SongSections.fixedWindows(duration: 215)

@Suite struct RegradeUnitTests {
    private func take(_ results: [SectionResult], alignment: Double? = nil) -> TakeSummary {
        TakeSummary(
            id: UUID(), date: date(0), kind: .fullRun(from: 0), songStart: 0.02, songEnd: 47, results: results,
            alignment: alignment)
    }

    @Test func aTakeIsLinedUpFromItsOwnLineAndGradedAtThatShift() throws {
        let before = take([SectionResult(section: 0, outcome: graded(0.4)), SectionResult(section: 1, outcome: graded(0.4))])
        // The take's notes land 40 ms ahead of where the melody has them.
        let regraded = Regrade.regrade(
            before, sections: sections, ids: [0, 1], tracks: tracks(from: 0.02, to: 47, shift: 0.04),
            melody: fullMelody(), threshold: 0.2)
        #expect(abs(try #require(regraded.alignment) - 0.04) < 0.002)
        for result in regraded.results {
            guard case .graded(let grade) = result.outcome else {
                Issue.record("part \(result.section) wasn't graded")
                continue
            }
            #expect(result.melody == .learned && grade.inTune >= 0.98)
        }
    }

    @Test func aTakeKeepsOneShiftForAllItsResults() throws {
        let line = tracks(from: 0.02, to: 47, shift: 0.04)
        // Part 0 was graded against the melody on the song's clock, because no lag could be found then. Part 1 is
        // graded now, and the take's line would find a lag today, but the take stays on the clock it was graded on.
        let onClock = take([
            SectionResult(section: 0, outcome: graded(0.6), melody: .learned),
            SectionResult(section: 1, outcome: graded(0.4)),
        ])
        let kept = Regrade.regrade(onClock, sections: sections, ids: [1], tracks: line, melody: fullMelody(), threshold: 0.2)
        #expect(kept.alignment == nil)
        guard case .graded(let offClock) = kept.results[1].outcome else {
            Issue.record("part 1 wasn't graded")
            return
        }
        #expect(kept.results[0] == onClock.results[0] && kept.results[1].melody == .learned)

        // A take with nothing graded against the melody yet is lined up, and does better on the same readings.
        let fresh = take([SectionResult(section: 1, outcome: graded(0.4))])
        let aligned = Regrade.regrade(fresh, sections: sections, ids: [1], tracks: line, melody: fullMelody(), threshold: 0.2)
        guard case .graded(let onTime) = aligned.results[0].outcome else {
            Issue.record("part 1 wasn't graded when lined up")
            return
        }
        #expect(onTime.inTune > offClock.inTune + 0.05)

        // A take that has an alignment keeps it, whatever its line says now.
        let known = take([SectionResult(section: 1, outcome: graded(0.4))], alignment: 0.01)
        let same = Regrade.regrade(known, sections: sections, ids: [1], tracks: line, melody: fullMelody(), threshold: 0.2)
        #expect(same.alignment == 0.01)
    }

    @Test func aTakeSavedWhileTheReadingsLoadedSurvivesTheMerge() throws {
        var saved = SongHistory(track: lantern, source: .fixedWindows, sections: sections)
        let old = take([SectionResult(section: 0, outcome: graded(0.4)), SectionResult(section: 1, outcome: graded(0.4))])
        saved.takes = [old]
        let regraded = Regrade.regrade(
            old, sections: sections, ids: [0, 1], tracks: tracks(from: 0.02, to: 47, shift: 0), melody: fullMelody(),
            threshold: 0.2)

        // By the time the readings are back, another take is in the history, and part 1 of the old one was regraded
        // some other way.
        var now = saved
        now.takes[0].results[1] = SectionResult(section: 1, outcome: graded(0.77), melody: .learned)
        let newer = take([SectionResult(section: 0, outcome: graded(0.9), melody: .learned)])
        now.takes.append(newer)

        let merged = Regrade.merge([regraded], into: now)
        #expect(merged.changed == [0])
        #expect(merged.history.takes.count == 2 && merged.history.takes[1] == newer)
        #expect(merged.history.takes[0].results[0].melody == .learned)
        #expect(merged.history.takes[0].results[1].outcome == graded(0.77))
        #expect(merged.history.takes[0].alignment == regraded.alignment)
        // A regraded take that is no longer in the history adds nothing.
        #expect(Regrade.merge([regraded], into: SongHistory(track: lantern, source: .fixedWindows, sections: sections)).changed.isEmpty)
    }
}

/// A song that was sung 30 times before melodies were learned, and then learned.
@MainActor
@Suite(.timeLimit(.minutes(2))) struct RegradeTests {
    private let scratch = FileManager.default.temporaryDirectory.appending(path: "highnote-regrade-\(UUID().uuidString)")

    /// How far take `n`'s song time is from the melody's.
    private func shift(_ n: Int) -> Double { Double(n % 7 - 3) * 0.012 }

    /// Thirty takes, written the way a version from before melodies wrote them: results with no melody, takes with no
    /// alignment. Twenty-four are full runs of the first three parts and six retry part 2. The readings of take 28
    /// are gone.
    private func writeOldHistory(_ store: SongHistoryStore) throws {
        var history = SongHistory(track: lantern, source: .fixedWindows, sections: sections)
        for n in 0..<30 {
            let full = n < 24
            let kind: TakeKind = full ? .fullRun(from: 0) : .retry(section: 2)
            let start = full ? 0.02 : 27.02
            let end = full ? 47.0 : 45.8
            let results = (full ? [0, 1, 2] : [2]).map {
                SectionResult(section: $0, outcome: graded(0.2 + Double(n) / 100))
            }
            history.takes.append(
                TakeSummary(id: UUID(), date: date(n), kind: kind, songStart: start, songEnd: end, results: results))
            try store.saveTracks(tracks(from: start, to: end, shift: shift(n)), take: history.takes[n].id, track: lantern)
        }
        try store.save(history)
        // The way a file from before melodies reads: neither key is there.
        let file = scratch.appending(path: lantern.storageID).appending(path: "history.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var takes = try #require(object["takes"] as? [[String: Any]])
        for index in takes.indices {
            takes[index].removeValue(forKey: "alignment")
            var results = try #require(takes[index]["results"] as? [[String: Any]])
            for slot in results.indices { results[slot].removeValue(forKey: "melody") }
            takes[index]["results"] = results
        }
        object["takes"] = takes
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: file)
        try FileManager.default.removeItem(
            at: scratch.appending(path: lantern.storageID).appending(path: "takes")
                .appending(path: "\(history.takes[28].id.uuidString).json"))
    }

    private func rig(_ store: SongHistoryStore) async -> ListenRig {
        let rig = ListenRig(store: store)
        rig.learner.loads[rig.track.storageID] = .found(fullMelody())
        return rig
    }

    @Test func oldTakesAreRegradedLikeWithLike() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        try writeOldHistory(store)
        let old = try #require(store.load(lantern))
        #expect(old.takes.count == 30 && old.takes.allSatisfy { $0.alignment == nil })
        #expect(old.takes.allSatisfy { $0.results.allSatisfy { $0.melody == .mix } })

        let rig = await rig(store)
        await rig.takes.refreshIdle()
        await rig.takes.waitForRegrade()

        let history = try #require(rig.takes.history)
        #expect(history.takes.count == 30 && history.takes.map(\.id) == old.takes.map(\.id))
        for (n, take) in history.takes.enumerated() {
            if n == 28 {
                // Its readings are gone, so it keeps the grade it had.
                #expect(take == old.takes[28])
                continue
            }
            #expect(abs(try #require(take.alignment) - shift(n)) < 0.003, "take \(n): \(String(describing: take.alignment))")
            for result in take.results {
                guard case .graded(let grade) = result.outcome else {
                    Issue.record("take \(n) part \(result.section) wasn't graded")
                    continue
                }
                #expect(result.melody == .learned && grade.inTune >= 0.9, "take \(n) part \(result.section): \(grade.inTune)")
            }
        }
        // The retry of part 2 is compared with the learned try before it, and not with the one that is still on the mix.
        let comparison = try #require(history.comparison(section: 2))
        #expect(comparison.latestTake == history.takes[29].id)
        #expect(comparison.previousTake == history.takes[27].id)
        // What was regraded is saved, and on screen.
        let saved = try #require(store.load(lantern))
        #expect(saved.takes.map(\.results) == history.takes.map(\.results))
        #expect(saved.takes.map(\.alignment) == history.takes.map(\.alignment))
        #expect(rig.takes.report?.rows[2].melody == .learned)
    }

    @Test func aRegradeIsIdempotent() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        try writeOldHistory(store)
        let rig = await rig(store)
        await rig.takes.refreshIdle()
        await rig.takes.waitForRegrade()
        // Every take with a result on the mix was tried once, including the one whose readings are gone.
        #expect(rig.takes.regradeLoads == 30)
        let history = try #require(rig.takes.history)
        let file = scratch.appending(path: lantern.storageID).appending(path: "history.json")
        let written = try Data(contentsOf: file)

        // The learner finishing again, and the screen refreshing, change nothing and read no readings.
        rig.learner.onLearned?(rig.track, fullMelody(), [SongSpan(0, 214)])
        rig.learner.onLearned?(rig.track, fullMelody(), [SongSpan(0, 214)])
        await rig.takes.refreshIdle()
        await rig.takes.waitForRegrade()
        #expect(rig.takes.regradeLoads == 30)
        #expect(rig.takes.history == history)
        #expect(try Data(contentsOf: file) == written)
        #expect(Regrade.pending(history, melody: fullMelody(), skipping: []).keys.count == 1)
    }

    @Test func aRequestWhileAPassRunsDoesNotStartAnotherPassBesideIt() async throws {
        let store = SongHistoryStore(directory: scratch, log: { _, _ in })
        defer { try? FileManager.default.removeItem(at: scratch) }
        try writeOldHistory(store)
        let rig = await rig(store)
        // The screen refresh starts a pass, which is off the main actor loading readings when the learner calls.
        await rig.takes.refreshIdle()
        while rig.takes.regradeLoads == 0 { await Task.yield() }
        rig.learner.onLearned?(rig.track, fullMelody(), [SongSpan(0, 214)])
        await rig.takes.waitForRegrade()
        #expect(rig.takes.regradeLoads == 30)
        #expect(rig.takes.history?.takes.count == 30)
        #expect(rig.takes.history?.takes.filter { $0.results.contains { $0.melody == .mix } }.count == 1)
    }
}
