import Foundation
import Testing

@testable import HighnoteCore

@Suite struct LearnedMelodyTests {
    private static let track = TrackInfo(
        title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 600,
        persistentID: "4C414E5445524E32")

    /// The twelve stretches of a 600 s song that the merges below leave unlearned.
    private static let gaps = [
        SongSpan(20, 26), SongSpan(61, 64), SongSpan(100, 118), SongSpan(150.5, 154), SongSpan(200, 209),
        SongSpan(260, 263.5), SongSpan(300, 330), SongSpan(380, 384), SongSpan(430, 447), SongSpan(480, 490),
        SongSpan(520, 524.5), SongSpan(560, 575),
    ]

    private struct Scratch {
        let url = FileManager.default.temporaryDirectory.appending(path: "highnote-melody-\(UUID().uuidString)")
        let logs = LogLines()
        var store: SongHistoryStore { SongHistoryStore(directory: url, log: { [logs] _, text in logs.add(text) }) }

        func tidy() { try? FileManager.default.removeItem(at: url) }

        func files(in track: TrackInfo) -> [String] {
            let folder = url.appending(path: track.storageID)
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        }
    }

    private final class LogLines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    /// Learned stretches are what lies between the gaps. Each one is split into overlapping excerpts, 40 in all.
    private static func excerpts() -> [(keep: SongSpan, id: Int)] {
        let learned = SongSpans.subtract([SongSpan(0, 600)], gaps)
        var pieces: [SongSpan] = []
        // How many excerpts each of the 13 learned stretches is cut into, 40 in all.
        let counts = [2, 3, 3, 3, 3, 4, 3, 4, 4, 3, 3, 3, 2]
        for (span, count) in zip(learned, counts) {
            // Each overlaps its neighbor by 5 s.
            let step = span.length / Double(count)
            for i in 0..<count {
                let start = max(span.start, (span.start + step * Double(i) - (i > 0 ? 2.5 : 0)).rounded())
                let end = min(span.end, (span.start + step * Double(i + 1) + 2.5).rounded())
                pieces.append(SongSpan(i == 0 ? span.start : start, i == count - 1 ? span.end : end))
            }
        }
        return pieces.enumerated().map { (keep: $0.element, id: $0.offset) }
    }

    @Test func mergeKeepsWhatWasLearnedAndReportsTheNew() {
        let pieces = Self.excerpts()
        #expect(pieces.count == 40, "\(pieces.count) excerpts")
        var order = Array(pieces.indices)
        var generator = SeededGenerator(seed: 11)
        order.shuffle(using: &generator)

        var melody = LearnedMelody(duration: 600)
        var owner = [Int?](repeating: nil, count: melody.frames.count)
        var newSeconds = 0.0
        for index in order {
            let piece = pieces[index]
            // Each excerpt's audio reaches 5 s past what it keeps, and its frames say which excerpt they came from.
            let audio = SongSpan(max(0, piece.keep.start - 5), min(600, piece.keep.end + 5))
            let first = Int((audio.start * 100).rounded())
            let count = Int((audio.length * 100).rounded())
            let frames = (0..<count).map { _ in MelodyFrame(midi: 40 + Double(piece.id), peak: 0.9) as MelodyFrame? }
            let added = melody.merge(frames, firstFrame: first, keep: [piece.keep])
            newSeconds += SongSpans.length(added)
            for k in Int((piece.keep.start * 100).rounded())..<Int((piece.keep.end * 100).rounded()) where owner[k] == nil {
                owner[k] = piece.id
            }
        }

        // The first excerpt merged over a frame owns it, and no later one changed it.
        for k in melody.frames.indices {
            if let id = owner[k] {
                #expect(melody.frames[k]?.midi == 40 + Double(id), "frame \(k)")
            } else {
                #expect(melody.frames[k] == nil, "frame \(k)")
            }
        }
        #expect(abs(newSeconds - SongSpans.length(melody.learned)) < 1e-6)
        #expect(melody.remaining().count == 12)
        for (found, expected) in zip(melody.remaining(), Self.gaps) {
            #expect(abs(found.start - expected.start) < 1e-9 && abs(found.end - expected.end) < 1e-9, "\(found)")
        }
        #expect(abs(melody.remainingSeconds - Self.gaps.reduce(0) { $0 + $1.length }) < 0.01)
    }

    @Test func storedFileRoundTripsAndStaysSmall() throws {
        var generator = SeededGenerator(seed: 5)
        var melody = LearnedMelody(duration: 600)
        // 55% of a ten-minute song is voiced, in runs.
        var frames: [MelodyFrame?] = []
        while frames.count < melody.frames.count {
            let voiced = Double.random(in: 0..<1, using: &generator) < 0.55
            let run = Int.random(in: 20...200, using: &generator)
            for _ in 0..<run where frames.count < melody.frames.count {
                if voiced {
                    let midi = (Double.random(in: 45...80, using: &generator) * 100).rounded() / 100
                    let peak = (Double.random(in: 0.2...1, using: &generator) * 1000).rounded() / 1000
                    frames.append(MelodyFrame(midi: midi, peak: peak))
                } else {
                    frames.append(nil)
                }
            }
        }
        melody.merge(frames, firstFrame: 0, keep: [SongSpan(0, 600)])
        #expect(melody.learned == [SongSpan(0, 600)])

        let scratch = Scratch()
        defer { scratch.tidy() }
        try scratch.store.saveMelody(melody, track: Self.track)
        let file = scratch.url.appending(path: Self.track.storageID).appending(path: "melody.json")
        let size = try #require(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size < 1_000_000, "\(size) bytes")
        guard case .found(let back) = scratch.store.readMelody(Self.track) else {
            Issue.record("the saved melody didn't read back")
            return
        }
        #expect(back == melody)
    }

    @Test func damagedFilesAreSetAside() throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let folder = scratch.url.appending(path: Self.track.storageID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "melody.json")

        var good = LearnedMelody(duration: 600)
        good.merge([MelodyFrame?](repeating: MelodyFrame(midi: 60, peak: 0.5), count: 3_000), firstFrame: 0, keep: [SongSpan(0, 30)])
        func json(_ edit: (inout [String: Any]) -> Void) throws -> Data {
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [String: Any])
            edit(&object)
            return try JSONSerialization.data(withJSONObject: object)
        }
        let cases: [(String, Data)] = [
            ("midi out of range", try json { object in
                var frames = object["frames"] as! [Any]
                frames[10] = [250.0, 0.5]
                object["frames"] = frames
            }),
            ("overlapping spans", try json { $0["learned"] = [[0.0, 20.0], [10.0, 30.0]] }),
            ("a wrong frame count", try json { object in object["frames"] = Array((object["frames"] as! [Any]).dropLast(7)) }),
            ("the wrong duration for the track", try json { $0["duration"] = 400.0 }),
            ("a version from the future", try json { $0["version"] = 9 }),
            ("invalid JSON", Data("{ not json".utf8)),
            ("33 MiB", Data(repeating: 0x20, count: 33 << 20)),
        ]
        for (index, (name, data)) in cases.enumerated() {
            try data.write(to: file)
            #expect(scratch.store.readMelody(Self.track) == .missing, "\(name)")
            #expect(!FileManager.default.fileExists(atPath: file.path), "\(name)")
            #expect(scratch.files(in: Self.track).filter { $0.hasPrefix("melody.corrupt.") }.count == index + 1, "\(name)")
        }
        #expect(scratch.logs.all.allSatisfy { $0 == "a learned melody was too big and was set aside" || $0 == "a learned melody couldn't be used and was set aside" })

        // A number that isn't one can't come from JSON, but a melody built in memory can hold it.
        for bad in [Double.nan, .infinity, -.infinity] {
            var damaged = good
            damaged.frames[5] = MelodyFrame(midi: bad, peak: 0.5)
            #expect(damaged.validated(for: Self.track) == nil, "midi \(bad)")
            damaged.frames[5] = MelodyFrame(midi: 60, peak: bad)
            #expect(damaged.validated(for: Self.track) == nil, "peak \(bad)")
        }
        #expect(good.validated(for: Self.track) == good)
    }

    @Test func framesOutsideTheLearnedStretchesAreClearedOnLoad() {
        var melody = LearnedMelody(duration: 600)
        melody.merge([MelodyFrame?](repeating: MelodyFrame(midi: 60, peak: 0.5), count: 1_000), firstFrame: 0, keep: [SongSpan(0, 10)])
        melody.frames[5_000] = MelodyFrame(midi: 70, peak: 0.5)
        #expect(melody.validated(for: Self.track)?.frames[5_000] == nil)
        #expect(melody.validated(for: Self.track)?.frames[999] != nil)
    }

    @Test func pointsAreTheLearnedFramesAndVoicingFollowsTheThreshold() {
        var melody = LearnedMelody(duration: 600)
        let frames = (0..<1_000).map { k -> MelodyFrame? in
            let peak: Double = k % 2 == 0 ? 0.1 : 0.5
            return MelodyFrame(midi: 60 + Double(k % 12), peak: peak)
        }
        melody.merge(frames, firstFrame: 0, keep: [SongSpan(0, 10)])
        let points = melody.points(from: 2, to: 4, threshold: 0.2)
        #expect(points.count == 200 && abs(points[0].song - 2) < 1e-9)
        #expect(points[0].midi == nil && points[1].midi == 60 + Double(201 % 12))
        #expect(melody.points(from: 8, to: 12, threshold: 0.2).count == 200)
        #expect(melody.points(from: 20, to: 30, threshold: 0.2).isEmpty)
        #expect(melody.covers(SongSpan(1, 9)) && !melody.covers(SongSpan(5, 12)) && melody.covers(SongSpan(5, 10.4)))
    }
}
