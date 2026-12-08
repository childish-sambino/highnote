import Foundation
import Synchronization
import Testing

@testable import HighnoteCore

/// A take controller wired to a fake player, fake audio, and a clock that only the test moves.
@MainActor
private struct Rig {
    let clock = FakeClock()
    let log = CallLog()
    let player: FakePlayer
    let audio: FakeAudio
    let lyrics: FakeLyrics
    let takes: TakeController

    init(playerState: PlayerState, lyrics: FakeLyrics = FakeLyrics(), store: SongHistoryStore? = nil) {
        let clock = clock
        player = FakePlayer(clock: clock, log: log, state: playerState)
        audio = FakeAudio(clock: clock, log: log)
        self.lyrics = lyrics
        takes = TakeController(
            player: player, audio: audio, lyrics: lyrics, store: store, now: { clock.now },
            sleep: { clock.sleep($0) })
    }

    /// Starts a full run and anchors it on a tap segment that begins 12 ms after `play`. Returns the anchor.
    func startAnchored() async -> Double {
        await takes.startFullRun()
        let anchor = player.lastPlayHost + 0.012
        audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 0.1, leadingZeroSeconds: 0.003)
        clock.now = player.lastPlayHost + 0.1
        await takes.tick()
        return anchor
    }
}

/// A history folder that is removed when the test is done with it.
private struct Scratch {
    let url = FileManager.default.temporaryDirectory.appending(path: "highnote-takes-\(UUID().uuidString)")

    var store: SongHistoryStore { SongHistoryStore(directory: url, log: { _, _ in }) }

    func tidy() { try? FileManager.default.removeItem(at: url) }
}

/// The made-up song's parts as a song with no takes yet would have them.
private func madeUpHistory(_ track: TrackInfo) throws -> SongHistory {
    let entries = SyncedLyrics.parse(try Fixture.text("made_up_song.lrc")).entries
    return SongHistory(
        track: track, source: .lyrics,
        sections: SongSections.sections(from: SongSections.lineWindows(entries, duration: track.duration)))
}

/// Feeds the fake audio a take that starts where the player landed: the song's line at 100 readings a second and a
/// perfect singer at 187.5, placed in host time through the fake's latencies. Returns the anchor.
@MainActor
private func sing(_ rig: Rig, seconds: Double) -> Double {
    let landed = rig.player.position
    let anchor = rig.player.lastPlayHost + 0.012
    rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + seconds, leadingZeroSeconds: nil)
    rig.audio.target = (0..<Int(seconds * 100)).map {
        PitchPoint(time: anchor + Double($0) * 0.01, midi: testMelody(landed + Double($0) * 0.01))
    }
    rig.audio.singer = (0..<Int(seconds * 187.5)).map {
        PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: testMelody(landed + Double($0) / 187.5))
    }
    return anchor
}

/// Ticks a running take every `step` seconds until it ends on its own.
@MainActor
private func run(_ rig: Rig, from anchor: Double, step: Double = 0.5) async {
    var n = 0
    while rig.takes.phase == .running, n < 1_000 {
        rig.clock.now = anchor + 0.2 + step * Double(n)
        await rig.takes.tick()
        n += 1
    }
}

private let otherSong = TrackInfo(
    title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")

@MainActor
@Suite struct TakeControllerTests {
    @Test func anchorsOnTheFirstTapSegmentThatStartsAfterPlay() async throws {
        let rig = Rig(playerState: .stopped)
        rig.audio.tapTimes = TapTimes(segmentStart: 990, newest: 995, leadingZeroSeconds: nil)
        await rig.takes.startFullRun()
        #expect(rig.takes.phase == .running)

        let calls = rig.log.calls
        let play = try #require(calls.lastIndex(of: "play"))
        let listen = try #require(calls.lastIndex(of: "listen"))
        let pause = try #require(calls.lastIndex(of: "pause"))
        let seek = try #require(calls.lastIndex(of: "seek 0.0"))
        #expect(listen < play)
        #expect(pause < seek)
        #expect(calls[seek..<play].contains("status"))

        // The tap's segment from before the pause doesn't count.
        let playHost = rig.player.lastPlayHost
        rig.clock.now = playHost + 0.1
        await rig.takes.tick()
        #expect(rig.takes.clock == nil)

        rig.audio.tapTimes = TapTimes(segmentStart: playHost + 0.012, newest: playHost + 0.14, leadingZeroSeconds: nil)
        rig.clock.now = playHost + 0.15
        await rig.takes.tick()
        #expect(rig.takes.clock == SongClock(anchorTapHost: playHost + 0.012, anchorSong: 0.02))
    }

    @Test func readingsMapToSongTimeThroughBothLatencies() async throws {
        let rig = Rig(playerState: .paused)
        await rig.takes.startFullRun()
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 10, leadingZeroSeconds: nil)
        rig.audio.target = (0..<1000).map { PitchPoint(time: anchor + Double($0) * 0.01, midi: 60) }
        rig.audio.singer = (0..<1875).map { PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: 60) }

        for step in 0...20 {
            rig.clock.now = anchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
        }
        rig.takes.requestStop()
        await rig.takes.tick()

        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].filter { $0 == "pause" }.count == 1)
        #expect(rig.takes.phase == .idle)

        let record = try #require(rig.takes.lastRecord)
        #expect(abs(record.singer[0].song - 0.02) < 1e-9)
        #expect(abs(record.target[500].song - 5.02) < 1e-9)
        #expect(record.target.count == 1000)
        #expect(record.singer.count == 1875)
        #expect(abs(record.songEnd - 10.01) < 1e-9)
    }

    @Test func pausingInMusicEndsTheTakeWithoutAnotherPause() async throws {
        let rig = Rig(playerState: .paused)
        _ = await rig.startAnchored()
        rig.player.state = .paused
        rig.clock.now = rig.player.lastPlayHost + 1.2
        await rig.takes.tick()

        #expect(rig.takes.phase == .idle)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(!rig.log.calls[play...].contains("pause"))
        #expect(!rig.audio.listening)
        #expect(rig.takes.lastRecord != nil)
    }

    @Test func aPrimeThatNeverReachesPlayingEndsPausedWithMusicFailed() async throws {
        let rig = Rig(playerState: .stopped)
        rig.player.playReachesPlaying = false
        await rig.takes.startFullRun()

        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].contains("pause"))
        #expect(rig.takes.problem == .musicFailed(0))
        #expect(rig.takes.phase == .idle)
        #expect(!rig.audio.listening)
    }

    @Test func aPlayThatFailsAfterTakingEffectIsPaused() async throws {
        let rig = Rig(playerState: .paused)
        rig.player.playError = .failed(-1712)
        await rig.takes.startFullRun()

        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].contains("pause"))
        #expect(rig.player.state == .paused)
        #expect(rig.takes.problem == .musicFailed(-1712))
        #expect(rig.takes.phase == .idle)
        #expect(!rig.audio.listening)
    }

    @Test func aStopDuringTheMainPlayPausesAndUnwindsWithoutATick() async throws {
        let rig = Rig(playerState: .paused)
        rig.player.onPlay = { [takes = rig.takes] in takes.requestStop() }
        await rig.takes.startFullRun()

        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].contains("pause"))
        #expect(rig.player.state == .paused)
        #expect(rig.takes.phase == .idle)
        #expect(!rig.audio.listening)
        #expect(rig.takes.lastRecord == nil)
    }

    @Test func aStopDuringThePrimeNeverOpensTheMic() async throws {
        let rig = Rig(playerState: .stopped)
        rig.player.onPlay = { [takes = rig.takes] in takes.requestStop() }
        await rig.takes.startFullRun()

        #expect(rig.log.calls.filter { $0 == "play" }.count == 1)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].contains("pause"))
        #expect(!rig.log.calls.contains("listen"))
        #expect(rig.player.state == .paused)
        #expect(rig.takes.phase == .idle)
    }

    @Test func aStopBeforeListeningNeverPlaysOrOpensTheMic() async throws {
        let rig = Rig(playerState: .paused)
        rig.player.onSeek = { [takes = rig.takes] in takes.requestStop() }
        await rig.takes.startFullRun()

        #expect(!rig.log.calls.contains("listen"))
        #expect(!rig.log.calls.contains("play"))
        #expect(rig.takes.phase == .idle)
    }

    @Test func aTakeStoppedByAnOutputChangeKeepsTheLatenciesItWasSungWith() async throws {
        let rig = Rig(playerState: .paused)
        await rig.takes.startFullRun()
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 5, leadingZeroSeconds: nil)
        rig.audio.target = (0..<500).map { PitchPoint(time: anchor + Double($0) * 0.01, midi: 60) }
        rig.audio.singer = (0..<900).map { PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: 60) }

        for step in 0...10 {
            rig.clock.now = anchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
        }
        // The app switches to the new device's latency, then asks the take to stop.
        rig.audio.outputLatency = 0.010
        rig.takes.requestStop(because: .outputChanged)
        rig.clock.now = anchor + 5.3
        await rig.takes.tick()

        #expect(rig.takes.problem == .outputChanged)
        let record = try #require(rig.takes.lastRecord)
        #expect(record.outputLatency == 0.160)
        #expect(abs(record.singer[0].song - 0.02) < 1e-9)
    }

    @Test func noTapDataEndsPausedWithNoMusicAudio() async throws {
        let rig = Rig(playerState: .paused)
        await rig.takes.startFullRun()
        rig.clock.now = rig.player.lastPlayHost + 3.1
        await rig.takes.tick()

        #expect(rig.takes.problem == .noMusicAudio)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].contains("pause"))
        #expect(rig.takes.phase == .idle)
        #expect(!rig.audio.listening)
    }

    @Test func tapDataWithoutAFreshSegmentEndsPausedWithCouldNotSync() async throws {
        let rig = Rig(playerState: .paused)
        await rig.takes.startFullRun()
        let playHost = rig.player.lastPlayHost
        // The tap is delivering, but its segment began before `play`.
        rig.audio.tapTimes = TapTimes(segmentStart: playHost - 1, newest: playHost + 2.5, leadingZeroSeconds: 0.5)
        rig.clock.now = playHost + 3.1
        await rig.takes.tick()

        #expect(rig.takes.problem == .couldNotSync)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].contains("pause"))
        #expect(rig.takes.phase == .idle)
        #expect(!rig.audio.listening)
    }

    @Test func aSecondTakeFromAnotherPositionMapsThroughItsOwnAnchor() async throws {
        let rig = Rig(playerState: .paused)
        let firstAnchor = await rig.startAnchored()
        rig.takes.requestStop()
        rig.clock.now += 0.2
        await rig.takes.tick()
        let first = try #require(rig.takes.lastRecord)
        #expect(first.clock == SongClock(anchorTapHost: firstAnchor, anchorSong: 0.02))

        rig.clock.now += 30
        await rig.takes.startFullRun(from: 42)
        let anchor = rig.player.lastPlayHost + 0.02
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 3, leadingZeroSeconds: nil)
        rig.audio.target = (0..<300).map { PitchPoint(time: anchor + Double($0) * 0.01, midi: 62) }
        rig.audio.singer = (0..<560).map { PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: 62) }
        for step in 0...6 {
            rig.clock.now = anchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
        }
        #expect(rig.takes.clock == SongClock(anchorTapHost: anchor, anchorSong: 42.02))
        rig.takes.requestStop()
        await rig.takes.tick()

        let second = try #require(rig.takes.lastRecord)
        #expect(second.id != first.id)
        #expect(second.kind == .fullRun(from: 42))
        #expect(abs(second.songStart - 42.02) < 1e-9)
        #expect(abs(second.target[100].song - 43.02) < 1e-9)
        #expect(abs(second.singer[0].song - 42.02) < 1e-9)
    }

    @Test func silenceAfterRealAudioIsJustTheSong() async throws {
        let rig = Rig(playerState: .paused)
        _ = await rig.startAnchored()
        rig.audio.tapLooksSilent = true
        rig.clock.now = rig.player.lastPlayHost + 0.5
        await rig.takes.tick()

        #expect(rig.takes.phase == .running)
        #expect(rig.takes.problem == nil)
    }

    @Test func silenceBeforeAnyAudioEndsWithNoMusicAudio() async throws {
        let rig = Rig(playerState: .paused)
        await rig.takes.startFullRun()
        rig.audio.tapLooksSilent = true
        rig.clock.now = rig.player.lastPlayHost + 0.5
        await rig.takes.tick()

        #expect(rig.takes.problem == .noMusicAudio)
        #expect(rig.takes.phase == .idle)
    }

    @Test func stoppingMidwayGradesOnlyFinishedSections() async throws {
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong())
        await rig.takes.startFullRun()
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 140, leadingZeroSeconds: nil)
        // The song's line and a perfect singer's, placed in host time through the same latencies as above.
        rig.audio.target = (0..<13_500).map {
            PitchPoint(time: anchor + Double($0) * 0.01, midi: testMelody(0.02 + Double($0) * 0.01))
        }
        rig.audio.singer = (0..<25_000).map {
            PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: testMelody(0.02 + Double($0) / 187.5))
        }

        var step = 0
        while true {
            rig.clock.now = anchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
            if let clock = rig.takes.clock, clock.song(tapHost: rig.clock.now) >= 125 { break }
            step += 1
            // The app sleeps between ticks, which is when the lyrics lookup gets to finish.
            await Task.yield()
        }
        // The listener hears 160 ms behind the tap, so at about 124.8 s the song is on its second chorus line.
        #expect(rig.takes.currentLine == "Let the weather find us")
        #expect(rig.takes.nextLine == "Every cloud is wearing yellow boots")
        rig.takes.requestStop()
        await rig.takes.tick()

        let report = try #require(rig.takes.report)
        #expect(report.source == .lyrics)
        #expect(report.rows.count == 10)
        for row in report.rows.prefix(5) {
            guard case .graded(let grade) = row.outcome else {
                Issue.record("section \(row.id) wasn't graded: \(row.outcome)")
                continue
            }
            #expect(grade.level == .spotOn)
        }
        for row in report.rows.dropFirst(5) {
            #expect(row.outcome == .notSung)
        }
        #expect(rig.takes.phase == .idle)
        #expect(rig.takes.currentLine == nil)
    }

    @Test func aSongWithoutSyncedLyricsIsGradedInFixedWindows() async throws {
        let rig = Rig(playerState: .paused, lyrics: FakeLyrics(lookup: .noSyncedLyrics))
        await rig.takes.startFullRun()
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 40, leadingZeroSeconds: nil)
        rig.audio.target = (0..<4000).map {
            PitchPoint(time: anchor + Double($0) * 0.01, midi: testMelody(0.02 + Double($0) * 0.01))
        }
        rig.audio.singer = (0..<7500).map {
            PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: testMelody(0.02 + Double($0) / 187.5))
        }
        for step in 0...80 {
            rig.clock.now = anchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
        }
        rig.takes.requestStop()
        await rig.takes.tick()

        let report = try #require(rig.takes.report)
        #expect(report.source == .fixedWindows)
        #expect(report.rows.count == 14)
        // The first window starts at 0:00, a few hundredths of a second before the take lands.
        for row in report.rows.prefix(2) {
            guard case .graded = row.outcome else {
                Issue.record("window \(row.id) wasn't graded: \(row.outcome)")
                continue
            }
        }
        #expect(report.rows[3].outcome == .notSung)
    }

    @Test func lyricsThatNeverReturnAreWaitedForTenSecondsThenTheTakeIsGradedInFixedWindows() async throws {
        let lyrics = FakeLyrics()
        lyrics.hangs = true
        let rig = Rig(playerState: .paused, lyrics: lyrics)
        _ = await rig.startAnchored()

        // What had been done when the wait began.
        var callsAtFirstWait: [String]?
        rig.clock.onSleep = { [log = rig.log] seconds in
            if seconds == 0.1, callsAtFirstWait == nil { callsAtFirstWait = log.calls }
        }
        let before = rig.clock.now
        rig.takes.requestStop()
        await rig.takes.tick()

        let waitStartCalls = try #require(callsAtFirstWait)
        let play = try #require(waitStartCalls.lastIndex(of: "play"))
        #expect(waitStartCalls[play...].contains("pause"))
        #expect(waitStartCalls[play...].contains("stop listening"))
        #expect(rig.clock.now - before >= 10)
        #expect(rig.takes.report?.source == .fixedWindows)
        #expect(rig.takes.phase == .idle)
    }

    @Test func stoppingNowDoesNotWaitForLyrics() async throws {
        let lyrics = FakeLyrics()
        lyrics.hangs = true
        let rig = Rig(playerState: .paused, lyrics: lyrics)
        _ = await rig.startAnchored()

        let before = rig.clock.now
        await rig.takes.stopNow()

        // Only the settle time passes.
        #expect(rig.clock.now - before < 1)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].contains("pause"))
        #expect(!rig.audio.listening)
        #expect(rig.player.state == .paused)
        #expect(rig.takes.phase == .idle)
        #expect(rig.takes.report?.source == .fixedWindows)
    }

    @Test func quittingDuringTheLyricsWaitEndsIt() async throws {
        let lyrics = FakeLyrics()
        lyrics.hangs = true
        let rig = Rig(playerState: .paused, lyrics: lyrics)
        _ = await rig.startAnchored()
        rig.clock.now += 0.5
        await rig.takes.tick()
        #expect(rig.takes.heardSong != nil)

        let before = rig.clock.now
        let stopping = Task { @MainActor [takes = rig.takes] in
            takes.requestStop()
            await takes.tick()
        }
        while rig.takes.phase != .finishing { await Task.yield() }
        #expect(rig.takes.heardSong == nil)
        await rig.takes.stopNow()
        await stopping.value

        #expect(rig.clock.now - before < 1)
        #expect(rig.takes.phase == .idle)
        #expect(rig.takes.report != nil)
    }

    @Test func aFailedTakeOnAnotherSongLeavesTheEarlierReportsLinesAlone() async throws {
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong())
        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()
        let report = try #require(rig.takes.report)
        #expect(report.lyricEntries.first?.text == "Paper boats are sailing down the gutter")

        // Another song, with its own lyrics, whose take fails before it anchors.
        rig.player.track = TrackInfo(
            title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")
        rig.lyrics.lookup = .found(id: 2, synced: "[00:05.00]a different line\n[00:09.00]\n")
        rig.audio.tapTimes = nil
        rig.audio.tapLooksSilent = true
        await rig.takes.startFullRun()
        await Task.yield()
        rig.clock.now = rig.player.lastPlayHost + 0.5
        await rig.takes.tick()

        #expect(rig.takes.problem == .noMusicAudio)
        #expect(rig.takes.lyricEntries.first?.text != "Paper boats are sailing down the gutter")
        let kept = try #require(rig.takes.report)
        #expect(kept.track.title == "Lantern Weather")
        #expect(kept.lyricEntries == report.lyricEntries)
    }

    @Test func retryPrerollsThreeSecondsAndStopsAfterTheTail() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        let track = try #require(rig.player.track)
        try scratch.store.save(try madeUpHistory(track))
        await rig.takes.refreshIdle()
        #expect(rig.takes.history?.sections.count == 10)

        await rig.takes.retry(section: 3)
        #expect(rig.takes.phase == .running)
        #expect(rig.log.calls.contains("seek 73.0"))
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 30, leadingZeroSeconds: nil)
        rig.clock.now = anchor + 0.2
        await rig.takes.tick()
        let landed = try #require(rig.takes.clock?.anchorSong)
        #expect(abs(landed - 73.02) < 1e-9)

        // Part 3 ends at 100. The tail is 0.6 s plus the 0.16 s the headphones delay the song, so the take
        // ends at tap song time 100.76.
        rig.clock.now = anchor + 27.70
        await rig.takes.tick()
        #expect(rig.takes.phase == .running)
        rig.clock.now = anchor + 27.80
        await rig.takes.tick()
        #expect(rig.takes.phase == .idle)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].filter { $0 == "pause" }.count == 1)
        #expect(!rig.audio.listening)

        let saved = try #require(scratch.store.load(track)?.takes.last)
        #expect(saved.kind == .retry(section: 3))
        #expect(abs(saved.songStart - 73.02) < 1e-9)
    }

    @Test func retryIsComparedWithTheEarlierTakeAndSurvivesARelaunch() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)

        // A full run 60 cents sharp everywhere, stopped at 125 s.
        await rig.takes.startFullRun()
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 140, leadingZeroSeconds: nil)
        rig.audio.target = (0..<13_500).map {
            PitchPoint(time: anchor + Double($0) * 0.01, midi: testMelody(0.02 + Double($0) * 0.01))
        }
        rig.audio.singer = (0..<25_000).map {
            PitchPoint(time: anchor + 0.164 + Double($0) / 187.5, midi: testMelody(0.02 + Double($0) / 187.5) + 0.6)
        }
        var step = 0
        while true {
            rig.clock.now = anchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
            if let clock = rig.takes.clock, clock.song(tapHost: rig.clock.now) >= 125 { break }
            step += 1
            await Task.yield()
        }
        rig.takes.requestStop()
        await rig.takes.tick()
        let history = try #require(rig.takes.history)
        for index in 0..<5 {
            guard case .graded(let grade) = history.rows()[index].outcome else {
                Issue.record("part \(index) wasn't graded")
                continue
            }
            #expect(grade.level == .workOnIt)
            #expect(grade.inTune < 0.05)
        }

        // Part 3 again, on key. Music was paused by the first take.
        rig.clock.now += 30
        await rig.takes.retry(section: 3)
        let retryAnchor = rig.player.lastPlayHost + 0.02
        rig.audio.tapTimes = TapTimes(segmentStart: retryAnchor, newest: retryAnchor + 30, leadingZeroSeconds: nil)
        rig.audio.target = (0..<2_900).map {
            PitchPoint(time: retryAnchor + Double($0) * 0.01, midi: testMelody(73.02 + Double($0) * 0.01))
        }
        rig.audio.singer = (0..<5_300).map {
            PitchPoint(time: retryAnchor + 0.164 + Double($0) / 187.5, midi: testMelody(73.02 + Double($0) / 187.5))
        }
        step = 0
        while rig.takes.phase == .running, step < 100 {
            rig.clock.now = retryAnchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
            step += 1
        }
        #expect(rig.takes.phase == .idle)

        let record = try #require(rig.takes.lastRecord)
        #expect(record.kind == .retry(section: 3))
        // The clock across a seek and a pause: 3.5 s after the anchor is 3.5 s after where the take landed.
        #expect(abs(record.target[350].song - 76.52) < 1e-9)

        let comparison = try #require(rig.takes.lastComparison)
        #expect(comparison.section == 3)
        #expect(comparison.latestTake == record.id)
        #expect(comparison.previousTake == history.takes[0].id)
        #expect(try #require(comparison.changePoints) >= 95)
        let rows = try #require(rig.takes.history).rows()
        #expect(rows.map(\.id) == Array(0..<10))
        // The parts still off key come first, and the one just practiced is the last that was graded.
        let order = TakeReport.practiceOrder(rows)
        #expect(Set(order.prefix(4).map(\.id)) == [0, 1, 2, 4])
        let lastGraded = order.last {
            if case .graded = $0.outcome { true } else { false }
        }
        #expect(lastGraded?.id == 3)
        #expect(rig.takes.report?.rows[3].outcome == rows[3].outcome)

        // A new store on the same folder, as after a relaunch, has the same history and the retry's readings.
        let reopened = scratch.store
        let track = try #require(rig.player.track)
        #expect(reopened.load(track)?.comparison(section: 3) == comparison)
        #expect(reopened.load(track)?.takes.count == 2)
        let tracks = try #require(reopened.loadTracks(take: record.id, track: track))
        #expect(tracks.target.count == record.target.count)
        #expect(tracks.singer.count == record.singer.count)
    }

    @Test func aRetryWhileMusicHasAnotherSongNeverTouchesMusic() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        try scratch.store.save(try madeUpHistory(try #require(rig.player.track)))
        await rig.takes.refreshIdle()
        rig.player.track = TrackInfo(
            title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")
        rig.log.calls = []

        await rig.takes.retry(section: 3)

        #expect(rig.takes.problem == .differentSong("Lantern Weather"))
        #expect(rig.takes.phase == .idle)
        for call in ["play", "pause", "seek 73.0", "listen"] {
            #expect(!rig.log.calls.contains(call), "\(call) was sent")
        }
        #expect(rig.player.state == .paused)
    }

    @Test func aDamagedHistoryIsSetAsideAndTheTakeStillGoesThrough() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        let track = try #require(rig.player.track)
        let folder = scratch.url.appending(path: track.storageID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"version":1,"sections":[{"id":0,"start":1e30"#.utf8).write(to: folder.appending(path: "history.json"))

        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()

        #expect(rig.takes.phase == .idle)
        #expect(rig.takes.report?.rows.count == 10)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains { $0.hasPrefix("history.corrupt.") })
        #expect(scratch.store.load(track)?.takes.count == 1)
    }

    @Test func idleShowsTheHistoryOfTheSongInMusicOrTheNewestOneWhenNothingPlays() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        let lantern = try #require(rig.player.track)
        let other = TrackInfo(
            title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")
        var otherHistory = SongHistory(
            track: other, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 200))
        otherHistory.takes.append(
            TakeSummary(
                id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000), kind: .fullRun(from: 0), songStart: 0,
                songEnd: 30, results: []))
        try scratch.store.save(try madeUpHistory(lantern))
        try scratch.store.save(otherHistory)
        // The other song was saved last.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: scratch.url.appending(path: other.storageID).appending(path: "history.json").path)

        // With nothing loaded in Music, the song saved last is shown.
        rig.player.track = nil
        await rig.takes.refreshIdle()
        #expect(rig.takes.report?.track == other)

        rig.player.track = lantern
        await rig.takes.refreshIdle()
        #expect(rig.takes.report?.track == lantern)
        await Task.yield()
        // The report's parts are labeled with the song's lyric lines once the lyrics arrive.
        #expect(rig.takes.report?.lyricEntries.first?.text == "Paper boats are sailing down the gutter")

        // Music moves to a song with no history: nothing of the first song's is left on screen.
        rig.player.track = TrackInfo(title: "New Song", artist: "Another Band", album: "", duration: 200, persistentID: "4E4557")
        await rig.takes.refreshIdle()
        #expect(rig.takes.report == nil)
        #expect(rig.takes.history == nil)

        rig.player.track = other
        await rig.takes.refreshIdle()
        #expect(rig.takes.report?.track == other)
        #expect(rig.takes.report?.source == .fixedWindows)
    }

    @Test func aRetryDoesNotWaitForLyricsThatHaveNotArrived() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let lyrics = FakeLyrics()
        lyrics.hangs = true
        let rig = Rig(playerState: .paused, lyrics: lyrics, store: scratch.store)
        try scratch.store.save(try madeUpHistory(try #require(rig.player.track)))
        await rig.takes.refreshIdle()

        await rig.takes.retry(section: 3)
        let anchor = rig.player.lastPlayHost + 0.012
        rig.audio.tapTimes = TapTimes(segmentStart: anchor, newest: anchor + 30, leadingZeroSeconds: nil)
        rig.clock.now = anchor + 0.2
        await rig.takes.tick()
        rig.takes.requestStop()
        let before = rig.clock.now
        await rig.takes.tick()

        // Only the settle time passes, and the take is in the history all the same.
        #expect(rig.clock.now - before < 1)
        #expect(rig.takes.phase == .idle)
        #expect(rig.takes.history?.takes.count == 1)
    }

    @Test func retryingTheLastWindowOfASongPausesBeforeTheSongEnds() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: FakeLyrics(), store: scratch.store)
        let track = try #require(rig.player.track)
        try scratch.store.save(
            SongHistory(track: track, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 215)))
        await rig.takes.refreshIdle()
        let last = try #require(rig.takes.history?.sections.last)
        #expect(last.end == 215)

        var pausedAt: Double?
        await rig.takes.retry(section: last.id)
        let landed = rig.player.position
        let anchor = sing(rig, seconds: 25)
        rig.player.onPause = { pausedAt = rig.clock.now }
        // The song reaches 215 s and Music goes on to the next track, as with a queue or Autoplay.
        var step = 0
        while rig.takes.phase == .running, step < 500 {
            rig.clock.now = anchor + 0.2 + 0.1 * Double(step)
            if landed + (rig.clock.now - anchor) >= 215 { rig.player.track = otherSong }
            await rig.takes.tick()
            step += 1
        }

        let pause = try #require(pausedAt)
        #expect(landed + (pause - anchor) < 215)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].filter { $0 == "pause" }.count == 1)
        #expect(rig.player.state == .paused)
        #expect(rig.player.track?.title == "Lantern Weather")
        #expect(!rig.audio.listening)
        guard case .graded = try #require(rig.takes.history?.rows().last).outcome else {
            Issue.record("the last part wasn't graded")
            return
        }
    }

    @Test(arguments: [(100.0, false), (212.9, false), (213.1, true), (214.2, true)])
    func aTrackThatChangesNearTheEndIsPausedAndASkipIsNot(song: Double, paused: Bool) async throws {
        let rig = Rig(playerState: .paused)
        let anchor = await rig.startAnchored()
        rig.player.track = otherSong
        rig.clock.now = anchor + (song - 0.02)
        await rig.takes.tick()

        #expect(rig.takes.phase == .idle)
        let play = try #require(rig.log.calls.lastIndex(of: "play"))
        #expect(rig.log.calls[play...].filter { $0 == "pause" }.count == (paused ? 1 : 0))
        #expect(rig.player.state == (paused ? .paused : .playing))
        #expect(!rig.audio.listening)
    }

    @Test func aStartPastTheEndOfTheSongPlaysItsLastSeconds() async throws {
        let rig = Rig(playerState: .paused)
        await rig.takes.startFullRun(from: 500)
        #expect(rig.log.calls.contains("seek 210.0"))
        #expect(rig.takes.phase == .running)
    }

    @Test func aSeekThatLandsPastTheStopPointPlaysNothing() async throws {
        let rig = Rig(playerState: .paused)
        rig.player.seekLanding = 300
        await rig.takes.startFullRun()
        #expect(rig.takes.problem == .musicFailed(0))
        #expect(!rig.log.calls.contains("play"))
        #expect(!rig.log.calls.contains("listen"))
        #expect(rig.takes.phase == .idle)
    }

    @Test func aRetryThatEndsWithoutAResultForItsPartShowsNoComparison() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        let track = try #require(rig.player.track)
        var history = try madeUpHistory(track)
        history.takes = [
            TakeSummary(
                id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000), kind: .fullRun(from: 0), songStart: 0.02,
                songEnd: 200,
                results: [
                    SectionResult(
                        section: 3,
                        outcome: .graded(
                            SectionGrade(inTune: 0.2, close: 0.4, medianCents: 0, coverage: 0.9, pairs: 400, level: .workOnIt)))
                ])
        ]
        try scratch.store.save(history)
        await rig.takes.refreshIdle()

        // A try that is sung through has a comparison.
        await rig.takes.retry(section: 3)
        await run(rig, from: sing(rig, seconds: 30))
        let first = try #require(rig.takes.lastComparison)
        #expect(first.latestTake == rig.takes.lastRecord?.id)

        // One stopped after 5 s has none, and the earlier one isn't left up as its result. The part stays known.
        rig.clock.now += 30
        await rig.takes.retry(section: 3)
        #expect(rig.takes.lastComparison == nil)
        let anchor = sing(rig, seconds: 30)
        for step in 0..<10 {
            rig.clock.now = anchor + 0.2 + 0.5 * Double(step)
            await rig.takes.tick()
        }
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.takes.phase == .idle)
        #expect(rig.takes.lastComparison == nil)
        #expect(rig.takes.lastRetrySection == 3)
        #expect(rig.takes.history?.takes.last?.results.isEmpty == true)

        // One that never hears Music has none either, and no part to select.
        rig.clock.now += 30
        rig.audio.tapTimes = nil
        await rig.takes.retry(section: 3)
        rig.clock.now = rig.player.lastPlayHost + 3.1
        await rig.takes.tick()
        #expect(rig.takes.problem == .noMusicAudio)
        #expect(rig.takes.lastComparison == nil)
        #expect(rig.takes.lastRetrySection == nil)
    }

    @Test func partsStayFixedAfterTheFirstTake() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        let track = try #require(rig.player.track)
        // The first take saw no lyrics, so the song has 14 fixed windows. Lyrics are found now.
        try scratch.store.save(
            SongHistory(track: track, source: .fixedWindows, sections: SongSections.fixedWindows(duration: 215)))

        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()

        #expect(rig.takes.history?.sections.count == 14)
        #expect(rig.takes.history?.source == .fixedWindows)
        let saved = try #require(scratch.store.load(track))
        #expect(saved.sections.count == 14)
        #expect(saved.takes.count == 1)
    }

    @Test func aHistoryThatCantBeOpenedIsNotReplacedByTheNextTake() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        let track = try #require(rig.player.track)
        try scratch.store.save(try madeUpHistory(track))
        let file = scratch.url.appending(path: track.storageID).appending(path: "history.json")
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }

        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()
        // The take ran and shows its grades, and says it wasn't saved. A second take is no different.
        #expect(rig.takes.report?.rows.count == 10)
        #expect(rig.takes.lastTakeNotSaved)
        rig.clock.now += 30
        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.takes.history?.takes.count == 2)
        #expect(rig.takes.lastTakeNotSaved)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == original)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().appending(path: "takes").path))
        let files = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(files == ["history.json"])
    }

    @Test func aHistoryThatOpensAgainIsSavedToAgain() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: scratch.store)
        let track = try #require(rig.player.track)
        let seeded = try madeUpHistory(track)
        try scratch.store.save(seeded)
        let file = scratch.url.appending(path: track.storageID).appending(path: "history.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }

        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.takes.lastTakeNotSaved)

        // The file opens again, and the idle screen reloads it after Music visits another song.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        rig.player.track = TrackInfo(
            title: "Other Song", artist: "Another Band", album: "", duration: 200, persistentID: "4F54484552")
        await rig.takes.refreshIdle()
        rig.player.track = track
        await rig.takes.refreshIdle()
        #expect(rig.takes.history?.takes.count == seeded.takes.count)

        rig.clock.now += 30
        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(!rig.takes.lastTakeNotSaved)
        #expect(scratch.store.load(track)?.takes.count == seeded.takes.count + 1)
    }

    @Test func aStopRequestedWhileTheHistoryLoadsSendsNothingToMusic() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let held = Mutex(false)
        // The take's history lookup is held until the stop has been asked for.
        let store = SongHistoryStore(
            directory: scratch.url, log: { _, _ in },
            afterRead: {
                held.withLock { $0 = true }
                gate.wait()
            })
        let rig = Rig(playerState: .paused, lyrics: FakeLyrics(), store: store)
        let starting = Task { @MainActor in await rig.takes.startFullRun() }
        while !held.withLock({ $0 }) { await Task.yield() }
        rig.takes.requestStop()
        gate.signal()
        await starting.value

        #expect(rig.takes.phase == .idle)
        for call in ["play", "pause", "seek 0.0", "listen"] {
            #expect(!rig.log.calls.contains(call), "\(call) was sent")
        }
        #expect(rig.takes.problem == nil)
    }

    @Test func aRetryStoresAResultForItsOwnPartOnly() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let rig = Rig(playerState: .paused, lyrics: FakeLyrics(), store: scratch.store)
        let track = try #require(rig.player.track)
        // A short part whose lines fall inside the 3 s run-up of the part after it.
        try scratch.store.save(
            SongHistory(
                track: track, source: .lyrics,
                sections: [
                    SongSection(id: 0, start: 11.5, end: 13.5, lines: [LineWindow(start: 11.5, end: 13.5)]),
                    SongSection(id: 1, start: 14, end: 30, lines: [LineWindow(start: 14, end: 30)]),
                ]))
        await rig.takes.refreshIdle()

        await rig.takes.retry(section: 1)
        #expect(rig.log.calls.contains("seek 11.0"))
        await run(rig, from: sing(rig, seconds: 24))

        let saved = try #require(rig.takes.history?.takes.last)
        #expect(saved.kind == .retry(section: 1))
        #expect(saved.songStart < 11.5)
        #expect(saved.results.map(\.section) == [1])
    }

    @Test func aHistoryLookupThatFinishesAfterATakeDoesNotReplaceIt() async throws {
        let scratch = Scratch()
        defer { scratch.tidy() }
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let reads = Mutex(0)
        let held = Mutex(false)
        // The first read, the idle refresh's, is held after it has read the disk, so it carries a stale answer.
        let store = SongHistoryStore(
            directory: scratch.url, log: { _, _ in },
            afterRead: {
                if reads.withLock({ $0 += 1; return $0 }) == 1 {
                    held.withLock { $0 = true }
                    gate.wait()
                }
            })
        let rig = Rig(playerState: .paused, lyrics: try FakeLyrics.madeUpSong(), store: store)
        let refresh = Task { @MainActor in await rig.takes.refreshIdle() }
        while !held.withLock({ $0 }) { await Task.yield() }

        _ = await rig.startAnchored()
        rig.takes.requestStop()
        await rig.takes.tick()
        #expect(rig.takes.history?.takes.count == 1)

        gate.signal()
        await refresh.value
        #expect(rig.takes.history?.takes.count == 1)
        #expect(rig.takes.report != nil)
    }
}
