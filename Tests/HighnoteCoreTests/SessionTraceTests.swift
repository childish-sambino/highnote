import Foundation
import Testing

@testable import HighnoteCore

@Suite struct SessionTraceTests {
    /// The app snapshots the history once a second from the oldest reading it still needs, so the snapshots
    /// overlap. Each reading must land in the file once.
    @Test func overlappingSnapshotsWriteEachReadingOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-trace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trace = SessionTrace(directory: directory, origin: 1000)
        let status = SessionTrace.Status(
            music: "Music is playing", microphone: "Microphone: test", output: "Headphones", inputLatency: 0.004,
            outputLatency: 0.02, diagnostics: SingerTracker.Diagnostics())

        // 187 singer readings and 100 target readings a second, as the app produces. The target runs 150 ms behind.
        let singer = (0..<561).map { i -> PitchPoint in
            let midi: Double? = i < 187 ? nil : 60 + Double(i % 12)
            return PitchPoint(time: 1000 + Double(i) / 187, midi: midi)
        }
        let target = (0..<285).map { i in PitchPoint(time: 1000 + Double(i) / 100, midi: 55) }

        // An event before the file exists waits for it.
        trace.appendEvent("clock", hostTime: 1000.5, fields: ["song": 0.02])

        // The first second is silent on both tracks, so there is nothing worth a file yet.
        trace.append(PitchSnapshot(singer: Array(singer[1..<187]), target: []), status: status, now: 1001)
        #expect(trace.fileURL == nil)

        trace.append(PitchSnapshot(singer: Array(singer[1..<374]), target: Array(target[1..<185])), status: status, now: 1002)
        trace.append(
            PitchSnapshot(singer: Array(singer[150..<561]), target: Array(target[100..<285])), status: status, now: 1003)
        trace.close()

        let url = try #require(trace.fileURL)
        var written: [String: [[Double?]]] = ["singer": [], "target": []]
        var statuses = 0
        var clocks: [[String: Any]] = []
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let type = try #require(object["type"] as? String)
            if type == "status" { statuses += 1 }
            if type == "clock" { clocks.append(object) }
            guard let points = object["points"] as? [[Any]] else { continue }
            written[type]! += points.map { pair in pair.map { ($0 as? NSNumber)?.doubleValue } }
        }

        #expect(statuses == 2)
        #expect(clocks.count == 1)
        #expect(clocks.first?["t"] as? Double == 0.5)
        #expect(clocks.first?["song"] as? Double == 0.02)
        #expect(written["singer"]!.count == 560)
        #expect(written["target"]!.count == 284)
        let times = written["singer"]!.map { $0[0]! }
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(abs(times[0] - 1.0 / 187) < 0.0001)
        #expect(written["singer"]![185][1] == nil)
        #expect(written["singer"]![186][1] == 60 + Double(187 % 12))
    }

    /// A take that never produced a voiced reading, such as one that couldn't hear Music, still leaves its events.
    @Test func eventsAreKeptForATakeWithNoVoicedReadings() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-trace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trace = SessionTrace(directory: directory, origin: 1000)
        trace.appendEvent("clock", hostTime: 1000.5, fields: ["song": 0.02])
        #expect(trace.fileURL == nil)
        trace.appendEvent("takeEnd", hostTime: 1003, fields: ["song": 2.52])
        trace.close()

        let url = try #require(trace.fileURL)
        let types = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { line in
            try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])["type"] as? String
        }
        #expect(types == ["session", "clock", "takeEnd"])
    }

    /// A report prints a device's label after the word "output", so the label is only the 8 hex characters.
    @Test func anOutputIsLabeledByHexAloneAndNeverByItsUID() {
        let uid = "AppleUSBAudioEngine:Placeholder:Headphones:1"
        let label = SessionTrace.outputLabel(forUID: uid)
        #expect(label == "44d945ca")
        #expect(label.count == 8)
        #expect(SessionTrace.outputLabel(forUID: "AppleUSBAudioEngine:Placeholder:Headphones:2") != label)
        #expect(SessionTrace.outputLabel(forUID: nil) == "unknown")
    }
}
