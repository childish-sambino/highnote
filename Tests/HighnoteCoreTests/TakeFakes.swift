import Foundation

@testable import HighnoteCore

/// A clock the take controller reads, and whose `sleep` moves it forward.
@MainActor
final class FakeClock {
    var now = 1000.0
    var onSleep: ((Double) -> Void)?

    func sleep(_ seconds: Double) {
        onSleep?(seconds)
        now += seconds
    }
}

@MainActor
final class CallLog {
    var calls: [String] = []
}

@MainActor
final class FakePlayer: MusicPlayer {
    let clock: FakeClock
    let log: CallLog
    var state: PlayerState
    var position = 0.0
    var track: TrackInfo? = TrackInfo(
        title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 215,
        persistentID: "4C414E5445524E31")
    /// How far past the requested position a seek lands.
    var seekLanding = 0.02
    var lastPlayHost = 0.0
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onSeek: (() -> Void)?
    /// When false, `play` is accepted but the state never reaches `.playing`, as with a slow streamed start.
    var playReachesPlaying = true
    /// Thrown by `play` after it has taken effect, as when Music acts on the event but the reply times out.
    var playError: MusicPlayerError?
    /// Thrown by `status`, as when Music has quit.
    var statusError: MusicPlayerError?
    /// Thrown by `seek` after it is logged, as when Music can't move.
    var seekError: MusicPlayerError?
    /// Runs when `status` is asked for, before it answers, so a test can hold a run at that step.
    var beforeStatus: (@MainActor () async -> Void)?

    init(clock: FakeClock, log: CallLog, state: PlayerState) {
        self.clock = clock
        self.log = log
        self.state = state
    }

    func access() async -> MusicAccess {
        log.calls.append("access")
        return .allowed
    }

    func requestAccess() async throws {
        log.calls.append("access")
    }

    func status() async throws -> PlayerStatus {
        log.calls.append("status")
        await beforeStatus?()
        if let statusError { throw statusError }
        return PlayerStatus(
            state: state, position: position, positionHostTime: clock.now, positionRoundTrip: 0.004, track: track)
    }

    func play() async throws {
        log.calls.append("play")
        if playReachesPlaying { state = .playing }
        lastPlayHost = clock.now
        onPlay?()
        if let playError { throw playError }
    }

    func pause() async throws {
        log.calls.append("pause")
        state = .paused
        onPause?()
    }

    func seek(to seconds: Double) async throws {
        log.calls.append("seek \(seconds)")
        if let seekError { throw seekError }
        position = seconds + seekLanding
        onSeek?()
    }
}

@MainActor
final class FakeAudio: TakeAudio {
    let clock: FakeClock
    let log: CallLog
    /// Both tracks sorted by time.
    var singer: [PitchPoint] = []
    var target: [PitchPoint] = []
    var tapTimes: TapTimes?
    var musicIsOutputting = false
    var tapLooksSilent = false
    var listening = false
    /// Music's output is muted: a silent listen is open.
    var muted = false
    var inputLatency = 0.004
    var outputLatency = 0.160
    var captureTimes: CaptureTimes?
    var armedFrom: Double?
    /// Whether the run that is open, or the last one, asked for a capture.
    var capturing = false
    var liveCapture: TapCapture?
    /// Thrown by either way of listening, as when the mic is denied.
    var startError: (any Error)?
    /// Runs once the tap is open, so a test can act while a run is starting.
    var onStart: (() -> Void)?

    init(clock: FakeClock, log: CallLog) {
        self.clock = clock
        self.log = log
    }

    func startListening(capture: Bool) async throws {
        log.calls.append("listen")
        if let startError { throw startError }
        listening = true
        capturing = capture
        // The tap keeps what it hears in a capture, as the real one does.
        liveCapture = capture ? TapCapture(sampleRate: 48_000) : nil
        singer = []
        target = []
        onStart?()
    }

    func startSilentListening(capture: Bool) async throws {
        log.calls.append("listen silently")
        if let startError { throw startError }
        listening = true
        muted = true
        capturing = capture
        liveCapture = capture ? TapCapture(sampleRate: 48_000) : nil
        singer = []
        target = []
        onStart?()
    }

    func armCapture(fromHost host: Double) {
        armedFrom = host
    }

    func takeCapture() -> TapCapture? {
        defer { liveCapture = nil }
        return liveCapture
    }

    func stopListening() {
        log.calls.append("stop listening")
        listening = false
        muted = false
    }

    func snapshot(since: Double) -> PitchSnapshot {
        PitchSnapshot(singer: slice(singer, since: since), target: slice(target, since: since))
    }

    /// The points with `since <= time <= now`, found by binary search.
    private func slice(_ points: [PitchPoint], since: Double) -> [PitchPoint] {
        func firstIndex(where isAtOrAfter: (Double) -> Bool) -> Int {
            var low = 0
            var high = points.count
            while low < high {
                let mid = (low + high) / 2
                if isAtOrAfter(points[mid].time) { high = mid } else { low = mid + 1 }
            }
            return low
        }
        let start = firstIndex { $0 >= since }
        let end = firstIndex { $0 > clock.now }
        return start < end ? Array(points[start..<end]) : []
    }
}

/// Answers every lookup with `lookup`.
@MainActor
final class FakeLyrics: LyricsSource {
    var lookup: LyricsLookup?
    /// The lookup never answers, as when the network hangs.
    var hangs = false

    init(lookup: LyricsLookup? = .notFound) {
        self.lookup = lookup
    }

    /// The made-up song in `Fixtures/made_up_song.lrc`.
    static func madeUpSong() throws -> FakeLyrics {
        FakeLyrics(lookup: .found(id: 1, synced: try Fixture.text("made_up_song.lrc")))
    }

    func lyrics(for track: TrackInfo) async -> LyricsLookup? {
        if hangs {
            try? await Task.sleep(for: .seconds(3600))
            return nil
        }
        return lookup
    }
}

/// A cycle of eight half-second notes with a little vibrato, in MIDI notes.
func testMelody(_ song: Double) -> Double {
    let notes = [60.0, 62, 64, 65, 67, 65, 64, 62]
    let index = Int(song / 0.5) % notes.count
    return notes[index] + 0.2 * sin(2 * Double.pi * 5.5 * song)
}

/// A learner that records what it is asked and learns nothing.
@MainActor
final class FakeLearner: MelodyLearning {
    struct Learned {
        var heard: HeardAudio
        var toLearn: [SongSpan]
        var track: TrackInfo
        var alignment: Double
        var fromTake: Bool
    }

    var canLearn: Bool
    var loads: [String: MelodyLoad] = [:]
    var learned: [Learned] = []
    var soFar: [HeardAudio] = []
    var yielding: [Bool] = []
    var requestedModel = 0
    var prepared = 0
    var runsEnded = 0
    var progressBySong: [String: LearningProgress] = [:]
    var onLearned: ((TrackInfo, LearnedMelody, [SongSpan]) -> Void)?
    /// Runs inside `loadMelody`, so a test can act while a lookup is in flight.
    var onLoad: (() -> Void)?

    init(canLearn: Bool = true) {
        self.canLearn = canLearn
    }

    func progress(for storageID: String) -> LearningProgress? {
        progressBySong[storageID]
    }

    func requestModel() {
        requestedModel += 1
    }

    func prepare() {
        prepared += 1
    }

    func runEnded() {
        runsEnded += 1
    }

    func loadMelody(for track: TrackInfo) async -> MelodyLoad {
        onLoad?()
        return loads[track.storageID] ?? .missing
    }

    func learn(_ heard: HeardAudio, toLearn: [SongSpan], track: TrackInfo, alignment: Double, fromTake: Bool) {
        learned.append(Learned(heard: heard, toLearn: toLearn, track: track, alignment: alignment, fromTake: fromTake))
    }

    func learnSoFar(_ heard: HeardAudio, track: TrackInfo) {
        soFar.append(heard)
    }

    func setYielding(_ value: Bool) {
        yielding.append(value)
    }
}
