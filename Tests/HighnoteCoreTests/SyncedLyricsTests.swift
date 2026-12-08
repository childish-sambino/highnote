import Testing

@testable import HighnoteCore

@Suite struct SyncedLyricsTests {
    @Test func parsesTheMadeUpSong() throws {
        let parsed = SyncedLyrics.parse(try Fixture.text("made_up_song.lrc"))
        #expect(parsed.entries.count == 59)
        #expect(parsed.entries.filter { !$0.text.isEmpty }.count == 53)
        #expect(parsed.entries.filter { $0.text.isEmpty }.count == 6)
        #expect(parsed.skippedLines == [])
        #expect(parsed.entries[0] == LyricEntry(time: 10, text: "Paper boats are sailing down the gutter"))
        #expect(parsed.entries.last == LyricEntry(time: 209, text: ""))
    }

    @Test func parsesStampVariantsOffsetAndTags() {
        let text =
            "[ar:Someone]\r\n[offset:+250]\r\n[00:01.5]first\r\n[00:02.345][00:10.00]twice\r\n[00:03]no fraction\r\n[00:04:50]colon fraction\r\nnot a lyric line\r\n[00:05.00]\r\n"
        let parsed = SyncedLyrics.parse(text)
        let expected: [(Double, String)] = [
            (1.25, "first"), (2.095, "twice"), (2.75, "no fraction"), (4.25, "colon fraction"), (4.75, ""),
            (9.75, "twice"),
        ]
        #expect(parsed.entries.count == expected.count)
        for (entry, want) in zip(parsed.entries, expected) {
            #expect(abs(entry.time - want.0) < 1e-9)
            #expect(entry.text == want.1)
        }
        #expect(parsed.skippedLines == [7])
    }

    @Test func groupsTheMadeUpSongIntoTenSections() throws {
        let entries = SyncedLyrics.parse(try Fixture.text("made_up_song.lrc")).entries
        let windows = SongSections.lineWindows(entries, duration: 215)
        #expect(windows.count == 53)

        func end(of start: Double) -> Double? { windows.first { abs($0.start - start) < 1e-9 }?.end }
        // Lines followed by an instrumental fill and no gap marker stop at the cap.
        for (start, want) in [(85.0, 91.0), (150, 156), (157, 163), (164, 170), (171, 177)] {
            #expect(end(of: start) == want)
        }
        #expect(end(of: 25.0) == 28.0)
        #expect(end(of: 206.5) == 209.0)

        let sections = SongSections.sections(from: windows)
        let expected: [(Double, Double, Int)] = [
            (10, 28, 6), (30, 45, 6), (45, 60, 6), (76, 100, 6), (102, 117, 6), (117, 132, 6), (140, 163, 3),
            (164, 177, 2), (179, 194, 6), (194, 209, 6),
        ]
        #expect(sections.count == expected.count)
        for (section, want) in zip(sections, expected) {
            #expect(section.start == want.0)
            #expect(section.end == want.1)
            #expect(section.lines.count == want.2)
        }
        #expect(sections.map(\.id) == Array(0..<10))
    }

    @Test func fixedWindowsTileTheSongAndTheLastOneAbsorbsTheRemainder() {
        let sections = SongSections.fixedWindows(duration: 215)
        #expect(sections.count == 14)
        #expect(sections[0].start == 0 && sections[0].end == 15)
        #expect(sections[13].start == 195 && sections[13].end == 215)
        #expect(SongSections.fixedWindows(duration: 9).map(\.end) == [9])
    }

    @Test(arguments: ["-inf", "inf", "nan", "-1e25", "1e25", "700000"])
    func anOffsetThatIsNotRealIsIgnored(_ offset: String) {
        let text = "[offset:\(offset)]\n[00:10.00]first\n[00:14.00]second\n[00:18.00]\n"
        let parsed = SyncedLyrics.parse(text)
        #expect(parsed.entries.map(\.time) == [10, 14, 18])
        let sections = SongSections.sections(from: SongSections.lineWindows(parsed.entries, duration: 60))
        #expect(sections.map(\.start) == [10])
        #expect(sections.map(\.end) == [18])
    }

    @Test func aRealOffsetStillShiftsTheLines() {
        #expect(SyncedLyrics.parse("[offset:-500000]\n[00:10.00]a\n").entries.map(\.time) == [510])
    }

    @Test func stampedLinesCountLinesNotStamps() {
        let parsed = SyncedLyrics.parse("[ar:x]\n[00:01.00][00:09.00]chorus\n[00:05.00]verse\n\nnot a lyric\n")
        #expect(parsed.entries.count == 3)
        #expect(parsed.stampedLines == 2)
        #expect(parsed.skippedLines == [5])
    }

    @Test func timesThatAreNotNumbersOrAreHugeStillFormat() {
        #expect(SongTime.clock(.infinity) == "0:00")
        #expect(SongTime.clock(.nan) == "0:00")
        #expect(SongTime.clock(-5) == "0:00")
        #expect(SongTime.clock(1e300) == "1440:00")
        #expect(SongTime.clock(75.9) == "1:15")
        #expect(SongTime.preciseClock(-.infinity) == "0:00.00")
        #expect(SongTime.preciseClock(1e300) == "1440:00.00")
        #expect(SongTime.preciseClock(77.456) == "1:17.46")
        #expect(SongSections.fixedWindows(duration: .infinity).count == 1)
        #expect(SongSections.fixedWindows(duration: 1e300).count == 5760)
        let odd = TrackInfo(title: "a", artist: "b", album: "", duration: .nan, persistentID: nil)
        #expect(!odd.storageID.isEmpty)
    }
}
