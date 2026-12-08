import Foundation
import Synchronization
import Testing
import os

@testable import HighnoteCore

private let lantern = TrackInfo(
    title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 215,
    persistentID: "4C414E5445524E31")

/// The made-up song's ten parts.
private func madeUpSections() throws -> [SongSection] {
    let entries = SyncedLyrics.parse(try Fixture.text("made_up_song.lrc")).entries
    return SongSections.sections(from: SongSections.lineWindows(entries, duration: 215))
}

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

private func take(_ n: Int, _ kind: TakeKind, _ results: [(Int, SectionOutcome)]) -> TakeSummary {
    TakeSummary(
        id: UUID(), date: date(n), kind: kind, songStart: 0.02, songEnd: 200,
        results: results.map { SectionResult(section: $0.0, outcome: $0.1) })
}

/// A directory that is removed when the test is done with it.
private struct Scratch {
    let url = FileManager.default.temporaryDirectory.appending(path: "highnote-history-\(UUID().uuidString)")

    func tidy() { try? FileManager.default.removeItem(at: url) }

    var historyFile: URL { url.appending(path: lantern.storageID).appending(path: "history.json") }
    /// Every copy of the song's history that was set aside.
    var setAsideFiles: [URL] {
        let folder = url.appending(path: lantern.storageID)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("history.corrupt.") }.sorted().map { folder.appending(path: $0) }
    }
}

private final class Lines: @unchecked Sendable {
    private let lines = Mutex<[String]>([])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

@Suite struct SongHistoryTests {
    @Test func aRetryIsComparedWithTheNewestGradedTryBeforeIt() throws {
        var history = SongHistory(track: lantern, source: .lyrics, sections: try madeUpSections())
        // Forty earlier takes, most of them full runs that cover the first parts of the song.
        for n in 0..<40 {
            if n % 4 == 3 {
                history.takes.append(take(n, .retry(section: 3), [(3, graded(0.10 + Double(n) / 100))]))
            } else {
                history.takes.append(
                    take(n, .fullRun(from: 0), (0..<5).map { ($0, graded(Double(n % 10) / 10 + 0.02)) }))
            }
        }
        // The last full run of the song, then three tries at part 3.
        history.takes.append(take(40, .fullRun(from: 0), [(3, graded(0.20))]))
        #expect(history.comparison(section: 3)?.latest == graded(0.20))
        // The run is compared with the retry just before it.
        let afterFull = try #require(history.comparison(section: 3))
        #expect(abs(try #require(afterFull.previous).inTune - 0.49) < 1e-9)
        #expect(abs(try #require(afterFull.changePoints) + 29) < 1e-9)

        history.takes.append(take(41, .retry(section: 3), [(3, .couldntHear(coverage: 0.1))]))
        let quiet = try #require(history.comparison(section: 3))
        #expect(quiet.latest == .couldntHear(coverage: 0.1))
        // The quiet try isn't graded, so the next one is compared with the 0.20 before it.
        #expect(quiet.previous?.inTune == 0.20)
        #expect(quiet.changePoints == nil)

        let third = take(42, .retry(section: 3), [(3, graded(0.62))])
        history.takes.append(third)
        let better = try #require(history.comparison(section: 3))
        #expect(better.latestTake == third.id)
        #expect(better.previousTake == history.takes[40].id)
        #expect(abs(try #require(better.changePoints) - 42) < 1e-9)
        #expect(better.previous?.inTune == 0.20)

        // A part with one try has nothing to compare with, and a part nobody sang has no comparison at all.
        #expect(history.comparison(section: 4)?.previous != nil)
        var single = SongHistory(track: lantern, source: .lyrics, sections: try madeUpSections())
        single.takes.append(take(0, .fullRun(from: 0), [(2, graded(0.5))]))
        #expect(single.comparison(section: 2)?.previous == nil)
        #expect(single.comparison(section: 2)?.changePoints == nil)
        #expect(single.comparison(section: 6) == nil)
    }

    @Test func aGradeAgainstTheMixIsNeverComparedWithOneAgainstTheLearnedMelody() throws {
        func result(_ inTune: Double, _ source: MelodySource) -> [SectionResult] {
            [SectionResult(section: 3, outcome: graded(inTune), melody: source)]
        }
        func attempt(_ n: Int, _ inTune: Double, _ source: MelodySource) -> TakeSummary {
            TakeSummary(
                id: UUID(), date: date(n), kind: .retry(section: 3), songStart: 70, songEnd: 100, results: result(inTune, source))
        }
        var history = SongHistory(track: lantern, source: .lyrics, sections: try madeUpSections())
        // Twenty tries on the mix, then ten against the melody, the way a song looks after it is learned.
        for n in 0..<20 { history.takes.append(attempt(n, 0.3 + Double(n) / 100, .mix)) }
        history.takes.append(attempt(20, 0.9, .learned))
        // The first try against the melody has none before it to compare with, though twenty are on the mix.
        let first = try #require(history.comparison(section: 3))
        #expect(first.previous == nil && first.previousTake == nil && first.changePoints == nil)

        for n in 21..<30 { history.takes.append(attempt(n, 0.5 + Double(n - 20) / 50, .learned)) }
        let latest = try #require(history.comparison(section: 3))
        #expect(latest.previousTake == history.takes[28].id)
        #expect(abs(try #require(latest.changePoints) - 2) < 1e-9)

        // A try on the mix after them is compared with the newest one on the mix.
        history.takes.append(attempt(30, 0.1, .mix))
        let mix = try #require(history.comparison(section: 3))
        #expect(mix.previousTake == history.takes[19].id)
        #expect(history.rows()[3].melody == .mix)
    }

    @Test func rowsHoldTheNewestOutcomeOfEveryPartInSongOrder() throws {
        var history = SongHistory(track: lantern, source: .lyrics, sections: try madeUpSections())
        let first = take(0, .fullRun(from: 0), (0..<5).map { ($0, graded(0.1)) })
        let retry = take(1, .retry(section: 3), [(3, graded(0.9))])
        history.takes = [first, retry]

        let rows = history.rows()
        #expect(rows.map(\.id) == Array(0..<10))
        #expect(rows[3].outcome == graded(0.9))
        #expect(rows[3].take == retry.id)
        #expect(rows[2].take == first.id)
        #expect(rows[7].outcome == .notSung)
        #expect(rows[7].take == nil)
        let order = TakeReport.practiceOrder(rows).map(\.id)
        #expect(order.prefix(4) == [0, 1, 2, 4])
        #expect(order[4] == 3)
    }
}

@Suite struct SongHistoryStoreTests {
    private func history(_ takes: [TakeSummary] = []) throws -> SongHistory {
        SongHistory(track: lantern, source: .lyrics, sections: try madeUpSections(), takes: takes)
    }

    /// Saves a history with a full run and a retry, then rewrites its file with `edit` applied to the text.
    private func saveEdited(_ scratch: Scratch, _ edit: (String) -> String) throws -> SongHistoryStore {
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        try store.save(
            try history([
                take(0, .fullRun(from: 0), [(0, graded(0.4)), (1, .couldntHear(coverage: 0.1)), (3, graded(0.3))]),
                take(1, .retry(section: 3), [(3, graded(0.8))]),
            ]))
        let text = try String(contentsOf: scratch.historyFile, encoding: .utf8)
        let edited = edit(text)
        #expect(edited != text, "the edit didn't change the file")
        try Data(edited.utf8).write(to: scratch.historyFile)
        return store
    }

    @Test func aHistoryAndItsTakesComeBackAfterARestart() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        let older = try history([take(0, .fullRun(from: 0), [(0, graded(0.4))])])
        try store.save(older)
        let newer = try history(older.takes + [take(1, .retry(section: 3), [(3, graded(0.8))])])
        try store.save(newer)

        // A full-length take: 215 s of the singer at 187.5 readings a second and the song at 100.
        let singer = (0..<40_312).map { index -> SongPoint in
            let midi: Double? = index % 9 == 0 ? nil : 60 + Double(index % 7)
            return SongPoint(song: Double(index) / 187.5, midi: midi)
        }
        let target = (0..<21_500).map { index -> SongPoint in
            let midi: Double? = index % 5 == 0 ? nil : 62
            return SongPoint(song: Double(index) * 0.01, midi: midi)
        }
        let tracks = TakeTracks(singer: singer, target: target)
        let id = newer.takes[1].id
        try store.saveTracks(tracks, take: id, track: lantern)

        let reopened = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        #expect(reopened.load(lantern) == newer)
        #expect(reopened.mostRecent() == newer)
        let loaded = try #require(reopened.loadTracks(take: id, track: lantern))
        #expect(loaded.singer.count == 40_312)
        #expect(loaded.target.count == 21_500)
        #expect(loaded.singer[9].midi == nil)
        #expect(abs(loaded.singer[40_000].song - 40_000 / 187.5) < 1e-4)
        #expect(reopened.loadTracks(take: UUID(), track: lantern) == nil)
    }

    @Test func theMostRecentHistoryIsTheNewestFileOfSeveral() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        var songs: [SongHistory] = []
        for n in 0..<6 {
            let track = TrackInfo(
                title: "Song \(n)", artist: "The Placeholder Band", album: "", duration: 200, persistentID: "ID\(n)")
            let song = SongHistory(track: track, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 200))
            try store.save(song)
            // Each file is written a minute after the one before it.
            let file = scratch.url.appending(path: "ID\(n)").appending(path: "history.json")
            try FileManager.default.setAttributes([.modificationDate: date(n)], ofItemAtPath: file.path)
            songs.append(song)
        }
        // Another song's lyrics cache has no history, and doesn't count.
        let cacheOnly = scratch.url.appending(path: "ID99")
        try FileManager.default.createDirectory(at: cacheOnly, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: cacheOnly.appending(path: "lyrics.json"))

        #expect(store.mostRecent() == songs[5])
    }

    @Test func aFileFromBeforeMelodiesWereLearnedReadsAsGradedAgainstTheMix() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = try saveEdited(scratch) {
            $0.replacingOccurrences(of: #""melody":"mix","#, with: "")
        }
        let loaded = try #require(store.load(lantern))
        #expect(loaded.takes.count == 2 && loaded.takes.allSatisfy { $0.alignment == nil })
        #expect(loaded.takes.allSatisfy { $0.results.allSatisfy { $0.melody == .mix } })
        // What it wrote itself reads back unchanged.
        try store.save(loaded)
        #expect(store.load(lantern) == loaded)
    }

    @Test(arguments: ["2.5", "-0.51"])
    func aTakeWithAnAlignmentNoLagSearchCouldGiveIsSetAside(_ alignment: String) throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        var aligned = take(0, .fullRun(from: 0), [(0, graded(0.4))])
        aligned.alignment = 0.02
        try store.save(try history([aligned]))
        #expect(store.load(lantern)?.takes.first?.alignment == 0.02)
        let text = try String(contentsOf: scratch.historyFile, encoding: .utf8)
        try Data(text.replacingOccurrences(of: #""alignment":0.02"#, with: #""alignment":\#(alignment)"#).utf8)
            .write(to: scratch.historyFile)

        #expect(store.load(lantern) == nil)
        #expect(scratch.setAsideFiles.count == 1)
    }

    @Test(arguments: [
        ("a part that ends at a time no song reaches", #""end":[0-9.e+-]+"#, #""end":1e30"#),
        ("parts whose ids skip", #""id":1,"#, #""id":7,"#),
        ("a share above one", #""inTune":[0-9.e+-]+"#, #""inTune":7.5"#),
        ("a negative coverage", #""coverage":[0-9.e+-]+"#, #""coverage":-1"#),
        ("a result for a part that doesn't exist", #"\}\},"section":3\}"#, #"}},"section":99}"#),
        ("a retry of a part that doesn't exist", #""retry":\{"section":3\}"#, #""retry":{"section":99}"#),
        ("a take that ends a million seconds in", #""songEnd":[0-9.e+-]+"#, #""songEnd":1e6"#),
        ("a count too big for an Int", #""pairs":[0-9]+"#, #""pairs":1e30"#),
        ("a version this app doesn't know", #""version":1"#, #""version":2"#),
    ])
    func aHistoryWithANumberThatMakesNoSenseIsSetAside(_ name: String, _ pattern: String, _ replacement: String) throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = try saveEdited(scratch) {
            $0.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }

        #expect(store.load(lantern) == nil, "\(name) was accepted")
        #expect(!FileManager.default.fileExists(atPath: scratch.historyFile.path))
        #expect(scratch.setAsideFiles.count == 1)
        // The song starts over: a new history saves beside the one set aside.
        try store.save(try history())
        #expect(store.load(lantern) != nil)
    }

    @Test func aHistoryThatIsNotJSONIsSetAsideAndAMissingOneIsNot() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        #expect(store.load(lantern) == nil)
        #expect(scratch.setAsideFiles.isEmpty)

        try store.save(try history([take(0, .fullRun(from: 0), [(0, graded(0.4))])]))
        let full = try Data(contentsOf: scratch.historyFile)
        try full.prefix(full.count / 2).write(to: scratch.historyFile)
        #expect(store.load(lantern) == nil)
        #expect(scratch.setAsideFiles.count == 1)
    }

    @Test func twoSetAsidesOfTheSameSongKeepBothCopies() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        try store.save(try history())
        let first = Data("first damaged copy".utf8)
        let second = Data("second damaged copy".utf8)

        try first.write(to: scratch.historyFile)
        #expect(store.load(lantern) == nil)
        try second.write(to: scratch.historyFile)
        #expect(store.load(lantern) == nil)

        let kept = try scratch.setAsideFiles.map { try Data(contentsOf: $0) }
        #expect(kept.count == 2)
        #expect(Set(kept) == [first, second])
    }

    @Test func aHistoryThatCantBeReadIsReportedAndLeftWhereItIs() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        try store.save(try history())
        let original = try Data(contentsOf: scratch.historyFile)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: scratch.historyFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: scratch.historyFile.path) }

        #expect(store.read(lantern) == .unreadable)
        #expect(store.load(lantern) == nil)
        #expect(store.mostRecent() == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: scratch.historyFile.path)
        #expect(try Data(contentsOf: scratch.historyFile) == original)
        #expect(scratch.setAsideFiles.isEmpty)
        // A song with no history at all isn't unreadable.
        #expect(store.read(TrackInfo(title: "New", artist: "Band", album: "", duration: 200, persistentID: "N1")) == .missing)
    }

    @Test func aHistoryFileBeyondTheSizeLimitIsSetAsideUnread() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        try store.save(try history())
        // Still valid JSON, so only its size gives it away.
        let handle = try FileHandle(forWritingTo: scratch.historyFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: " "), count: SongHistoryStore.maxHistoryBytes))
        try handle.close()

        #expect(store.load(lantern) == nil)
        #expect(scratch.setAsideFiles.count == 1)
    }

    @Test func aHistoryCopiedIntoAnotherSongsFolderIsNotUsed() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        try store.save(try history())
        let other = TrackInfo(title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")
        let folder = scratch.url.appending(path: "4F54484552")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: scratch.historyFile, to: folder.appending(path: "history.json"))

        #expect(store.load(other) == nil)
        #expect(store.load(lantern) != nil)
    }

    @Test func readingsThatCantBeDrawnAreNotLoaded() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url, log: { _, _ in })
        let id = UUID()
        let folder = scratch.url.appending(path: lantern.storageID).appending(path: "takes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(id.uuidString).json")

        try Data(#"{"singer":[[1.0,60.0],[2.0,null]],"target":[[1.0,60.0]]}"#.utf8).write(to: file)
        #expect(store.loadTracks(take: id, track: lantern)?.singer.count == 2)
        for bad in [
            #"{"singer":[[1.0,1e30]],"target":[]}"#, #"{"singer":[[1e30,60.0]],"target":[]}"#,
            #"{"singer":[[1.0,60.0]],"target":[[1.0,-5.0]]}"#, #"{"singer":[[1.0,60.0]"#,
        ] {
            try Data(bad.utf8).write(to: file)
            #expect(store.loadTracks(take: id, track: lantern) == nil, "\(bad) was accepted")
        }
    }

    @Test func aSongWhoseIDWouldEscapeItsFolderIsNeverWritten() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let store = SongHistoryStore(directory: scratch.url.appending(path: "Songs"), log: { _, _ in })
        for id in ["../escape", "a/b", "..", "."] {
            let track = TrackInfo(title: "Odd", artist: "The Placeholder Band", album: "", duration: 200, persistentID: id)
            let song = SongHistory(track: track, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 200))
            #expect(throws: (any Error).self) { try store.save(song) }
            #expect(store.load(track) == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appending(path: "escape").path))
    }

    @Test func logLinesNeverHoldTheSongOrAPath() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let track = TrackInfo(
            title: "Secret Title", artist: "Private Artist", album: "Hidden Album", duration: 215, persistentID: "ABC")
        let lines = Lines()
        let store = SongHistoryStore(directory: scratch.url, log: { lines.add($1) })
        let folder = scratch.url.appending(path: "ABC")
        let song = SongHistory(track: track, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 215))

        // A history that isn't JSON, readings that aren't, and a history that can't be opened.
        try store.save(song)
        try Data("not json".utf8).write(to: folder.appending(path: "history.json"))
        #expect(store.load(track) == nil)
        let id = UUID()
        try store.saveTracks(TakeTracks(singer: [], target: []), take: id, track: track)
        try Data("not json".utf8).write(to: folder.appending(path: "takes").appending(path: "\(id.uuidString).json"))
        #expect(store.loadTracks(take: id, track: track) == nil)
        try store.save(song)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.appending(path: "history.json").path)
        #expect(store.load(track) == nil)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: folder.appending(path: "history.json").path)

        #expect(lines.all.count == 3)
        for line in lines.all {
            for secret in ["Secret", "Private", "Hidden", "ABC", scratch.url.path, NSHomeDirectory(), "/"] {
                #expect(!line.contains(secret), "\(line) holds \(secret)")
            }
        }
    }
}
