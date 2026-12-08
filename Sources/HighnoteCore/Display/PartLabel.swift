import Foundation

/// How a part of the song is named: by words from its lyrics where it has them, else by its time range.
public enum PartLabel {
    /// The longest a label runs before it is cut.
    public static let maximumCharacters = 32
    /// The axis label's limits: its first words, and no more than this many characters.
    public static let axisWords = 3
    public static let axisCharacters = 18
    /// A line with fewer words than this is filler, such as a single "Oh".
    public static let minimumWords = 3

    /// The first line of the part with at least three words, else its first non-empty line, cut at a space with an
    /// ellipsis when it runs past 32 characters. A part without lyrics is its time range, "0:15–0:30".
    public static func text(for section: SongSection, entries: [LyricEntry], source: SectionsSource) -> String {
        let range = Self.range(for: section)
        guard source == .lyrics else { return range }
        let lines = Self.lines(for: section, entries: entries).map(\.text)
        guard let chosen = lines.first(where: { wordCount($0) >= minimumWords }) ?? lines.first else { return range }
        return cut(chosen, to: maximumCharacters)
    }

    /// When the part starts and ends, "1:16–1:40".
    public static func range(for section: SongSection) -> String {
        "\(SongTime.clock(section.start))–\(SongTime.clock(section.end))"
    }

    /// One lyric line of a part: when it starts and what it says.
    public struct Line: Sendable, Equatable {
        public var start: Double
        public var text: String

        public init(start: Double, text: String) {
            self.start = start
            self.text = text
        }
    }

    /// The part's lyric lines that have words, in order. A line's words are the lyric entry stamped at its start.
    public static func lines(for section: SongSection, entries: [LyricEntry]) -> [Line] {
        section.lines.compactMap { line in
            entries.first { abs($0.time - line.start) < 1e-6 && !$0.text.isEmpty }.map { Line(start: line.start, text: $0.text) }
        }
    }

    /// The first three words of `text`, at most 18 characters, cut at a space.
    public static func axisLabel(_ text: String) -> String {
        var words = text.split(separator: " ").prefix(axisWords).map(String.init)
        while words.count > 1, words.joined(separator: " ").count > axisCharacters { words.removeLast() }
        let joined = words.joined(separator: " ")
        return joined.count > axisCharacters ? String(joined.prefix(axisCharacters)) : joined
    }

    /// When the part starts, "m:ss".
    public static func start(for section: SongSection) -> String {
        SongTime.clock(section.start)
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(separator: " ").count
    }

    /// `text` cut at the last space at or before `limit` characters, with "…" after it. A single word longer than the
    /// limit has no space to cut at, so it is cut at the limit.
    private static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit + 1)
        let kept = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? String(text.prefix(limit))
        return kept + "…"
    }
}
