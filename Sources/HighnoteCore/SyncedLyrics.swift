import Foundation

/// One stamped line of synced lyrics. Empty text marks a gap, such as an instrumental break or the end.
public struct LyricEntry: Sendable, Equatable {
    public var time: Double
    public var text: String

    public init(time: Double, text: String) {
        self.time = time
        self.text = text
    }
}

/// Reads LRC text: one `[mm:ss.xx]` stamp per line, several stamps per line, and an `[offset:±ms]` tag.
public enum SyncedLyrics {
    /// The largest `[offset:]` that is taken as real.
    public static let maxOffsetSeconds = 600.0

    /// `stampedLines` counts the lines that carry a stamp, which is fewer than `entries` when a line has several.
    public static func parse(_ text: String) -> (entries: [LyricEntry], skippedLines: [Int], stampedLines: Int) {
        var entries: [LyricEntry] = []
        var skipped: [Int] = []
        var stampedLines = 0
        var offsetSeconds = 0.0

        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            var rest = Substring(line)
            var stamps: [Double] = []
            while let (seconds, remainder) = stamp(at: rest) {
                stamps.append(seconds)
                rest = remainder
            }

            if stamps.isEmpty {
                if let seconds = offset(in: line) {
                    offsetSeconds = seconds
                } else if !isTag(line) {
                    skipped.append(index + 1)
                }
                continue
            }
            stampedLines += 1
            let lyric = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            for seconds in stamps { entries.append(LyricEntry(time: seconds, text: lyric)) }
        }

        let shifted = entries.map { LyricEntry(time: max(0, $0.time - offsetSeconds), text: $0.text) }
        // Equal times keep their order in the text.
        let sorted = shifted.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
        return (sorted.map(\.element), skipped, stampedLines)
    }

    /// Reads `[m:ss]`, `[m:ss.f]`, or `[m:ss:f]` at the start of `text`. The fraction is read as decimal digits, so
    /// "5" is 0.5, "50" is 0.50, and "345" is 0.345.
    private static func stamp(at text: Substring) -> (Double, Substring)? {
        var cursor = text
        guard cursor.first == "[" else { return nil }
        cursor = cursor.dropFirst()

        guard let minutes = digits(&cursor, 1...3), cursor.first == ":" else { return nil }
        cursor = cursor.dropFirst()
        guard let seconds = digits(&cursor, 1...2) else { return nil }

        var fraction = 0.0
        if let separator = cursor.first, separator == "." || separator == ":" {
            var afterSeparator = cursor.dropFirst()
            guard let digits = digitRun(&afterSeparator, 1...3) else { return nil }
            fraction = Double("0." + digits) ?? 0
            cursor = afterSeparator
        }
        guard cursor.first == "]" else { return nil }
        return (Double(minutes) * 60 + Double(seconds) + fraction, cursor.dropFirst())
    }

    private static func digits(_ text: inout Substring, _ count: ClosedRange<Int>) -> Int? {
        digitRun(&text, count).flatMap { Int($0) }
    }

    /// Takes a run of ASCII digits from the front of `text`, leaving the rest. Nil when the run is too short or too long.
    private static func digitRun(_ text: inout Substring, _ count: ClosedRange<Int>) -> String? {
        let run = text.prefix { $0.isASCII && $0.isNumber }
        guard count.contains(run.count) else { return nil }
        text = text.dropFirst(run.count)
        return String(run)
    }

    /// The seconds in an `[offset:+250]` tag, which counts milliseconds, in any letter case. A value that isn't a
    /// number, or that shifts the lyrics by more than `maxOffsetSeconds`, isn't a real offset and is ignored.
    private static func offset(in line: String) -> Double? {
        let lowered = line.lowercased()
        guard lowered.hasPrefix("[offset:"), lowered.hasSuffix("]") else { return nil }
        let value = lowered.dropFirst("[offset:".count).dropLast()
        guard let milliseconds = Double(value.trimmingCharacters(in: .whitespaces)), milliseconds.isFinite,
            abs(milliseconds) / 1000 <= maxOffsetSeconds
        else { return nil }
        return milliseconds / 1000
    }

    /// A metadata line such as `[ar:Someone]`.
    private static func isTag(_ line: String) -> Bool {
        guard line.hasPrefix("["), line.hasSuffix("]"), let first = line.dropFirst().first else { return false }
        guard !line.dropFirst().dropLast().contains("]") else { return false }
        return (first.isASCII && first.isLetter) || first == "#"
    }
}
