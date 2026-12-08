import Foundation
import HighnoteCore

// Looks a song up on LRCLIB the way the app does and prints how its synced lyrics group into sections: counts and
// times only, never any lyric text. Nothing is cached or written to disk.
//
// usage: highnote-lyrics <track name> <artist> [album] [duration seconds]

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: highnote-lyrics <track name> <artist> [album] [duration seconds]\n".utf8))
    exit(2)
}
let album = arguments.count > 3 ? arguments[3] : ""
let duration = arguments.count > 4 ? Double(arguments[4]).flatMap { $0.isFinite ? $0 : nil } ?? 0 : 0
let track = TrackInfo(title: arguments[1], artist: arguments[2], album: album, duration: duration, persistentID: nil)

let client = LyricsClient(cacheDirectory: nil)
guard let lookup = await client.lyrics(for: track) else {
    print("Couldn't reach LRCLIB.")
    exit(1)
}
guard case .found(let id, let synced) = lookup else {
    print("LRCLIB has no synced lyrics for this song.")
    exit(1)
}

let parsed = SyncedLyrics.parse(synced)
let totalLines = synced.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
let entries = parsed.entries
let textEntries = entries.filter { !$0.text.isEmpty }
let windows = SongSections.lineWindows(entries, duration: duration)
// A line is capped when the next stamp comes more than the cap after it.
let capped = windows.filter { window in
    (entries.first { $0.time > window.start }?.time ?? .infinity) > window.start + SongSections.maxLineSeconds + 1e-9
}.count

print("record \(id)")
print("\(parsed.stampedLines) stamped lines, \(parsed.skippedLines.count) skipped, \(totalLines) lines in all")
if entries.count != parsed.stampedLines { print("\(entries.count) stamps, since some lines have more than one") }
print("\(textEntries.count) lyric lines (\(capped) capped), \(entries.count - textEntries.count) gap markers")
let sections = SongSections.sections(from: windows)
print("\(sections.count) sections")
for section in sections {
    let span = section.end - section.start
    print("\(SongTime.preciseClock(section.start))–\(SongTime.preciseClock(section.end))  \(String(format: "%.1f", span)) s  \(section.lines.count) lines")
}
exit(parsed.skippedLines.isEmpty ? 0 : 1)
