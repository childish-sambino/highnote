import Foundation

/// The span of a song during which one lyric line is sung.
public struct LineWindow: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

/// A stretch of a song that is practiced and graded as one part.
public struct SongSection: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    /// The first line's start.
    public var start: Double
    /// The last line's end.
    public var end: Double
    public var lines: [LineWindow]

    public init(id: Int, start: Double, end: Double, lines: [LineWindow]) {
        self.id = id
        self.start = start
        self.end = end
        self.lines = lines
    }
}

public enum SectionsSource: String, Codable, Sendable {
    case lyrics
    case fixedWindows
}

/// Groups a song's lyric lines into parts of roughly 10 to 25 seconds.
public enum SongSections {
    /// A line never runs longer than this, which keeps an instrumental fill after it out of the line.
    public static let maxLineSeconds = 6.0
    /// A gap this long between lines starts a new passage.
    public static let longGapSeconds = 4.0
    public static let maxSectionSeconds = 25.0
    public static let minSectionSeconds = 8.0
    public static let mergeLimitSeconds = 30.0
    /// How much an uneven split costs, per second of difference between the two halves.
    public static let gapWeight = 0.1
    public static let windowSeconds = 15.0

    /// Each lyric line's text with the span it is sung in. A line runs to the next stamp, whether that stamp has
    /// text or marks a gap, and no longer than `maxLineSeconds`.
    static func lyricLines(_ entries: [LyricEntry], duration: Double) -> [(window: LineWindow, text: String)] {
        var lines: [(window: LineWindow, text: String)] = []
        var lastStart: Double?
        for entry in entries where !entry.text.isEmpty {
            let start = entry.time
            if lastStart == start { continue }
            lastStart = start
            let next = entries.first { $0.time > start }?.time ?? (duration > start ? duration : start + maxLineSeconds)
            lines.append((LineWindow(start: start, end: min(next, start + maxLineSeconds)), entry.text))
        }
        return lines
    }

    public static func lineWindows(_ entries: [LyricEntry], duration: Double) -> [LineWindow] {
        lyricLines(entries, duration: duration).map(\.window)
    }

    /// Splits at long gaps, splits what is still too long where the gap is widest and the halves are even, and
    /// merges what is too short into a neighbor.
    public static func sections(from windows: [LineWindow]) -> [SongSection] {
        guard !windows.isEmpty else { return [] }

        var passages: [[LineWindow]] = [[windows[0]]]
        for window in windows.dropFirst() {
            if window.start - passages[passages.count - 1].last!.end >= longGapSeconds {
                passages.append([window])
            } else {
                passages[passages.count - 1].append(window)
            }
        }

        var parts = passages.flatMap { split($0) }
        merge(&parts)
        return parts.enumerated().map { index, lines in
            SongSection(id: index, start: lines[0].start, end: lines[lines.count - 1].end, lines: lines)
        }
    }

    /// `n` equal windows tiled from the start of the song, the last one running to the end.
    public static func fixedWindows(duration: Double) -> [SongSection] {
        // A length that isn't a number, or is beyond a day, still gives a bounded list.
        let count = duration.isFinite ? max(1, Int(min(duration, 86_400) / windowSeconds)) : 1
        return (0..<count).map { index in
            let start = Double(index) * windowSeconds
            let end = index == count - 1 ? duration : Double(index + 1) * windowSeconds
            return SongSection(id: index, start: start, end: end, lines: [LineWindow(start: start, end: end)])
        }
    }

    private static func span(_ lines: [LineWindow]) -> Double {
        lines[lines.count - 1].end - lines[0].start
    }

    private static func split(_ passage: [LineWindow]) -> [[LineWindow]] {
        guard passage.count > 1, span(passage) > maxSectionSeconds else { return [passage] }

        var best: (index: Int, valid: Bool, score: Double)?
        for boundary in 1..<passage.count {
            let left = Array(passage[..<boundary])
            let right = Array(passage[boundary...])
            let leftSpan = span(left)
            let rightSpan = span(right)
            let gap = right[0].start - left[left.count - 1].end
            let unevenness = abs(leftSpan - rightSpan)
            let valid = min(leftSpan, rightSpan) >= minSectionSeconds
            let score = valid ? gap - gapWeight * unevenness : -unevenness
            // A cut that leaves both sides long enough beats any that doesn't. Ties keep the earlier cut.
            if let current = best, current.valid != valid ? current.valid : current.score >= score { continue }
            best = (boundary, valid, score)
        }
        guard let cut = best?.index else { return [passage] }
        return split(Array(passage[..<cut])) + split(Array(passage[cut...]))
    }

    /// Merges the shortest part under the minimum into the neighbor across the smaller gap, when the result isn't
    /// too long, until nothing can merge.
    private static func merge(_ parts: inout [[LineWindow]]) {
        while true {
            let short = parts.indices.filter { span(parts[$0]) < minSectionSeconds }
                .sorted { (span(parts[$0]), $0) < (span(parts[$1]), $1) }
            var merged = false
            for index in short {
                let neighbors = [index - 1, index + 1].filter { parts.indices.contains($0) }.sorted {
                    gap(parts, index, $0) < gap(parts, index, $1)
                }
                guard let other = neighbors.first(where: { combinedSpan(parts, index, $0) <= mergeLimitSeconds })
                else { continue }
                let first = min(index, other)
                parts[first] = parts[first] + parts[first + 1]
                parts.remove(at: first + 1)
                merged = true
                break
            }
            if !merged { return }
        }
    }

    private static func gap(_ parts: [[LineWindow]], _ a: Int, _ b: Int) -> Double {
        let (earlier, later) = a < b ? (a, b) : (b, a)
        return parts[later][0].start - parts[earlier][parts[earlier].count - 1].end
    }

    private static func combinedSpan(_ parts: [[LineWindow]], _ a: Int, _ b: Int) -> Double {
        let (earlier, later) = a < b ? (a, b) : (b, a)
        return parts[later][parts[later].count - 1].end - parts[earlier][0].start
    }
}
