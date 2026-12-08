import Foundation
import Testing

@testable import HighnoteCore

@Suite struct PartLabelTests {
    private static func section(_ id: Int, lines: [(Double, Double)]) -> SongSection {
        SongSection(
            id: id, start: lines[0].0, end: lines[lines.count - 1].1, lines: lines.map { LineWindow(start: $0.0, end: $0.1) })
    }

    @Test func labelsSkipFillerAndNeverCutWords() throws {
        let entries = [
            LyricEntry(time: 10, text: "Oh"), LyricEntry(time: 13, text: "Paper boats are sailing"),
            LyricEntry(time: 16, text: "Down the gutter"),
            LyricEntry(time: 30, text: "Every window on the street is lit in amber and gold"),
            LyricEntry(time: 33, text: "Hush"),
        ]
        let filler = Self.section(0, lines: [(10, 13), (13, 16), (16, 19)])
        #expect(PartLabel.text(for: filler, entries: entries, source: .lyrics) == "Paper boats are sailing")

        // 51 characters, cut at the last space that keeps it to 32.
        let long = Self.section(1, lines: [(30, 33), (33, 36)])
        let text = PartLabel.text(for: long, entries: entries, source: .lyrics)
        #expect(text == "Every window on the street is…")
        #expect(text.dropLast().count <= 32)

        // With nothing but short lines, the first one is the label.
        let short = Self.section(2, lines: [(10, 13)])
        #expect(PartLabel.text(for: short, entries: entries, source: .lyrics) == "Oh")

        let windows = SongSections.fixedWindows(duration: 180)
        #expect(PartLabel.text(for: windows[1], entries: [], source: .fixedWindows) == "0:15–0:30")
        #expect(PartLabel.start(for: windows[2]) == "0:30")
        #expect(PartLabel.axisLabel("Every window on the street is lit") == "Every window on")
        #expect(PartLabel.axisLabel("Hold the lantern higher") == "Hold the lantern")
        #expect(PartLabel.axisLabel("Extraordinarily sunny afternoon") == "Extraordinarily")

        // The made-up song repeats a chorus, so those parts read alike and are told apart by where they start.
        let song = SyncedLyrics.parse(try Fixture.text("made_up_song.lrc")).entries
        let parts = SongSections.sections(from: SongSections.lineWindows(song, duration: 215))
        let choruses = parts.filter { PartLabel.text(for: $0, entries: song, source: .lyrics) == "Hold the lantern higher" }
        #expect(choruses.count == 3)
        #expect(Set(choruses.map(PartLabel.start(for:))).count == 3)
        // The second line of each chorus repeats too, so the ten parts read as six different labels.
        #expect(Set(parts.map { PartLabel.text(for: $0, entries: song, source: .lyrics) }).count == 6)
    }
}
