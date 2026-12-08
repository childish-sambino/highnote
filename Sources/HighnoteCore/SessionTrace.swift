import CryptoKit
import Foundation

/// Writes a session's pitch readings to a JSON Lines file as it goes, so the session can be measured and
/// replayed afterward. It holds numbers only, never audio. Times are host seconds since the trace began, as
/// read, with the latencies in each status line for lining the two tracks up.
public final class SessionTrace {
    public struct Status {
        public var music: String
        public var microphone: String
        public var output: String
        public var inputLatency: Double
        public var outputLatency: Double
        public var diagnostics: SingerTracker.Diagnostics

        public init(
            music: String, microphone: String, output: String, inputLatency: Double, outputLatency: Double,
            diagnostics: SingerTracker.Diagnostics
        ) {
            self.music = music
            self.microphone = microphone
            self.output = output
            self.inputLatency = inputLatency
            self.outputLatency = outputLatency
            self.diagnostics = diagnostics
        }
    }

    /// Tells output devices apart in a trace without naming one: the first 8 hex characters of the SHA-256 of the
    /// device's UID, or "unknown" without a UID.
    public static func outputLabel(forUID uid: String?) -> String {
        guard let uid else { return "unknown" }
        return SHA256.hash(data: Data(uid.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Highnote/Sessions", directoryHint: .isDirectory)
    }

    /// The file, once a voiced reading has given the session something to keep.
    public private(set) var fileURL: URL?

    private let directory: URL
    private let origin: Double
    private let started: Date
    private var handle: FileHandle?
    private var lastSinger: Double
    private var lastTarget: Double
    /// Event lines written before the file opens, kept until it does.
    private var pending = ""

    /// `origin` is the host time the session began. Readings before it are left out.
    public init(directory: URL, origin: Double, started: Date = Date()) {
        self.directory = directory
        self.origin = origin
        self.started = started
        lastSinger = origin
        lastTarget = origin
    }

    /// The host time to snapshot the history from on the next append.
    public var since: Double { min(lastSinger, lastTarget) }

    /// Writes one event line with its host time as seconds since the trace began. Until the file opens, the
    /// line waits and goes out ahead of the next append's readings.
    public func appendEvent(_ type: String, hostTime: Double, fields: [String: Any]) {
        var object = fields
        object["type"] = type
        object["t"] = rounded(hostTime - origin, places: 4)
        let line = objectLine(object)
        if let handle {
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            pending += line
            // A take that never had a voiced reading still leaves its events.
            if type == "takeEnd" { flushPending() }
        }
    }

    /// Opens the file for events that are still waiting, if there are any.
    private func flushPending() {
        guard handle == nil, !pending.isEmpty, open() else { return }
        try? handle?.write(contentsOf: Data(pending.utf8))
        pending = ""
    }

    /// Appends the snapshot's readings that are newer than the last ones written, then the status.
    public func append(_ snapshot: PitchSnapshot, status: Status, now: Double) {
        let singer = snapshot.singer.filter { $0.time > lastSinger }
        let target = snapshot.target.filter { $0.time > lastTarget }
        if handle == nil {
            guard (singer + target).contains(where: { $0.midi != nil }), open() else { return }
        }
        if let last = singer.last { lastSinger = last.time }
        if let last = target.last { lastTarget = last.time }

        var lines = pending
        pending = ""
        if !singer.isEmpty { lines += pointsLine("singer", singer) }
        if !target.isEmpty { lines += pointsLine("target", target) }
        let d = status.diagnostics
        lines += objectLine([
            "type": "status", "t": rounded(now - origin, places: 3), "music": status.music,
            "microphone": status.microphone, "output": status.output,
            "inputLatency": rounded(status.inputLatency, places: 5),
            "outputLatency": rounded(status.outputLatency, places: 5), "windows": d.windows, "quiet": d.tooQuiet,
            "unclear": d.unclear, "voiced": d.voiced, "octaveJumps": d.octaveJumps,
            "peakDb": d.peakRMS > 0 ? rounded(20 * log10(Double(d.peakRMS)), places: 1) : -120,
            "floorDb": d.floorRMS > 0 && d.floorRMS.isFinite ? rounded(20 * log10(Double(d.floorRMS)), places: 1) : -120,
        ])
        try? handle?.write(contentsOf: Data(lines.utf8))
    }

    public func close() {
        flushPending()
        try? handle?.close()
        handle = nil
    }

    private func open() -> Bool {
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyy-MM-dd-HHmmss"
        let url = directory.appending(path: "\(name.string(from: started)).jsonl")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let header = objectLine(["type": "session", "version": 1, "started": started.ISO8601Format()])
            try Data(header.utf8).write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            self.handle = handle
            fileURL = url
            return true
        } catch {
            return false
        }
    }

    /// `{"type":"singer","points":[[seconds,midi],...]}`, with null for an unvoiced reading.
    private func pointsLine(_ type: String, _ points: [PitchPoint]) -> String {
        let pairs = points.map { point in
            String(format: "[%.4f,", point.time - origin) + (point.midi.map { String(format: "%.3f]", $0) } ?? "null]")
        }
        return "{\"type\":\"\(type)\",\"points\":[\(pairs.joined(separator: ","))]}\n"
    }

    private func objectLine(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private func rounded(_ value: Double, places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }
}
