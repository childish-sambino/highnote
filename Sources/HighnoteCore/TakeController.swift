import Foundation
import Observation

/// The tap's segment times, as the take needs them to line the song position up with the tap.
public struct TapTimes: Sendable, Equatable {
    /// The host time of the current tap segment's first sample.
    public var segmentStart: Double
    /// The host time one past the newest tap sample.
    public var newest: Double
    /// How long the segment stayed exactly zero before its first nonzero sample.
    public var leadingZeroSeconds: Double?

    public init(segmentStart: Double, newest: Double, leadingZeroSeconds: Double?) {
        self.segmentStart = segmentStart
        self.newest = newest
        self.leadingZeroSeconds = leadingZeroSeconds
    }
}

/// The mic, the tap, and their history, which a take opens at its start and closes at its end.
@MainActor
public protocol TakeAudio: AnyObject {
    /// Opens the mic and the tap. With `capture`, the tap's audio is also kept in memory for learning. Throws a
    /// `TakeProblem`.
    func startListening(capture: Bool) async throws
    /// Opens the tap with Music's own output muted, and never the mic. Throws a `TakeProblem`.
    func startSilentListening(capture: Bool) async throws
    /// Closes whatever is open, and with it the mute.
    func stopListening()
    func snapshot(since: Double) -> PitchSnapshot
    var tapTimes: TapTimes? { get }
    var tapLooksSilent: Bool { get }
    /// Whether Music's audio process is producing output right now.
    var musicIsOutputting: Bool { get }
    var inputLatency: Double { get }
    var outputLatency: Double { get }
    /// What the run's capture has heard so far, in the tap's host time. Nil without a capture.
    var captureTimes: CaptureTimes? { get }
    /// Starts the capture at the first frame at or after `fromHost`.
    func armCapture(fromHost: Double)
    /// The running run's capture, to read while it grows.
    var liveCapture: TapCapture? { get }
    /// Hands over the finished run's capture and forgets it, so the audio isn't kept past the run.
    func takeCapture() -> TapCapture?
}

public enum TakeKind: Codable, Sendable, Equatable {
    case fullRun(from: Double)
    /// A take of one part of the song, by its index in the song's history.
    case retry(section: Int)
}

/// What a run of the controller is for: a take that is sung and graded, or a silent listen to the stretch of the
/// song learned from.
public enum RunPurpose: Sendable, Equatable {
    case take(TakeKind)
    case listen(SongSpan)
}

extension RunPurpose {
    /// A listen over only the parts of a song of `duration` seconds that aren't learned yet, rather than all of it.
    public func isFinishingListen(duration: Double) -> Bool {
        guard case .listen(let span) = self else { return false }
        return !(span.start == 0 && span.end >= duration - 1)
    }
}

/// How far a silent listen has got. A listen of the whole song counts seconds of song. One that finishes a song counts
/// the seconds the listens play, from each one's run-up to the end of its tail, and `total` is all of them, so it starts
/// at the number Finish learning showed.
public struct ListenProgress: Sendable, Equatable {
    public var heard: Double
    public var total: Double
    /// The listen covers only parts of the song that weren't learned yet.
    public var finishing: Bool

    public init(heard: Double, total: Double, finishing: Bool) {
        self.heard = heard
        self.total = total
        self.finishing = finishing
    }
}

public enum TakeProblem: Error, Sendable, Equatable {
    case musicNotRunning
    case controlDenied
    case noSong
    case musicFailed(Int)
    case noMusicAudio
    case couldNotSync
    case micUnavailable(String)
    case modelNotReady(String)
    case outputChanged
    /// A retry was asked for while Music has another song loaded. The title is the song to switch back to.
    case differentSong(String)
    /// A listen was asked for, or was under way, and the vocal model can't learn.
    case vocalModelNotReady
}

public enum TakePhase: Sendable, Equatable {
    case idle, waitingForPermission, preparing, running, finishing
}

public enum TakeEvent: Sendable {
    case anchored(tapHost: Double, song: Double, duration: Double)
    case position(hostTime: Double, roundTrip: Double, song: Double)
    case ended(tapHost: Double, song: Double, pausedPosition: Double?, leadingZeroSeconds: Double?)
    /// How far the run's own song time is from the learned melody's, from a lag search. `lag` and `cents` are nil
    /// when no lag could be trusted, and `frames` is then how many readings the search had to go on.
    case aligned(tapHost: Double, lag: Double?, frames: Int, cents: Double?)
}

/// What a finished take heard, in song time.
public struct TakeRecord: Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var kind: TakeKind
    public var track: TrackInfo
    public var clock: SongClock
    public var songStart: Double
    public var songEnd: Double
    public var inputLatency: Double
    public var outputLatency: Double
    public var singer: [SongPoint]
    public var target: [SongPoint]

    public init(
        id: UUID, date: Date, kind: TakeKind, track: TrackInfo, clock: SongClock, songStart: Double,
        songEnd: Double, inputLatency: Double, outputLatency: Double, singer: [SongPoint], target: [SongPoint]
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.track = track
        self.clock = clock
        self.songStart = songStart
        self.songEnd = songEnd
        self.inputLatency = inputLatency
        self.outputLatency = outputLatency
        self.singer = singer
        self.target = target
    }
}

/// Runs a take: pauses Music at an exact position, opens the mic and the tap, plays, and watches until the take
/// ends. It anchors a `SongClock` on the first tap sample after `play`, then converts what the mic and the tap
/// heard to song time. While the song plays it shows the current lyric line, and afterward it grades each part of
/// the song and adds the take to the song's history, against the song's learned melody where it covers a part and
/// against the take's own line on the mix elsewhere. When the melody grows to cover a part that was graded against
/// the mix, that part is graded again from the take's saved readings. A retry plays one part with a short run-up.
/// While a take plays any stretch the melody has learned, the lane draws those notes ahead of the playhead, lined up
/// with the take by a shift that eases toward what the take's own line says. The app calls `tick()` every 100 ms while
/// a run goes on.
///
/// A silent listen is a run too, and goes through the same steps with Music's output muted and the mic never
/// opened. It has no singer, no grade, and no history entry. It hands the audio the tap heard to a learner, which
/// learns the song's melody from it. Every way a run ends pauses Music when this app played it and closes the tap,
/// and with it the mute. The next queued run starts only when the app asks for it after a run has ended.
@MainActor
@Observable
public final class TakeController {
    public static let preRollSeconds = 3.0
    public static let endMarginSeconds = 0.3
    public static let anchorTolerance = 0.02
    public static let anchorTimeout = 3.0
    public static let pollInterval = 1.0
    public static let settleSeconds = 0.4
    public static let stateWaitSeconds = 2.0
    public static let outputStopWaitSeconds = 1.0
    /// How much of the song the listener hears past the end of a retried part before the retry stops. The stop
    /// point in the tap's frame adds the output latency on top, since the tap hears the song that much before the
    /// listener does.
    public static let retryTailSeconds = 0.6
    /// A take never starts closer to the end of the song than this, so a start past the end still plays something.
    public static let minimumPlayableSeconds = 5.0
    /// A track that changes this close to the end of the song is the song ending, with Music playing on into the next
    /// track.
    public static let songEndWindowSeconds = 2.0
    /// A finishing listen starts this long before the part it learns, and goes on this long after it. The model has
    /// song to hear on both sides, and the run's own line overlaps what is learned already by enough voiced readings to
    /// line the two up.
    static let listenRunUpSeconds = 12.0
    /// How often a first listen hands what it has heard to the learner.
    private static let learnPushSeconds = 1.0
    private static let stateStepSeconds = 0.05
    /// How far ahead the next lyric line shows.
    private static let nextLineSeconds = 8.0
    /// How long a finished take waits for the lyrics before it grades with fixed windows.
    private static let lyricsWaitSeconds = 10.0
    private static let lyricsStepSeconds = 0.1

    public private(set) var phase = TakePhase.idle
    public private(set) var problem: TakeProblem?
    /// The running or last take's song.
    public private(set) var track: TrackInfo?
    /// The song Music has loaded, refreshed while idle.
    public private(set) var nowPlaying: TrackInfo?
    public private(set) var access: MusicAccess?
    /// The song position the listener is hearing, while a take runs.
    public private(set) var heardSong: Double?
    /// The running take's anchor, once the first tap sample after `play` has arrived.
    public private(set) var clock: SongClock?
    public private(set) var lastRecord: TakeRecord?
    /// What the running run is for, from the moment it is known until the run ends.
    public private(set) var purpose: RunPurpose?
    /// The learned melody of `melodyTrack`, which is the song on screen or the one being run.
    public private(set) var melody: LearnedMelody?
    public private(set) var melodyTrack: TrackInfo?
    /// How far the running listen has got.
    public private(set) var listenProgress: ListenProgress?
    /// The song a listen has just heard from start to end, whether or not everything it heard is learned yet.
    public private(set) var wholeListenSong: String?
    /// The newest outcome for every part of the song on screen: the last take's song, or the one Music has loaded
    /// when Highnote has a history for it.
    public private(set) var report: TakeReport?
    /// What is saved about `report`'s song.
    public private(set) var history: SongHistory?
    /// How the last retry went against the try before it. It is set only when that retry produced a result for its
    /// part, and cleared when any take begins or another song takes over.
    public private(set) var lastComparison: SectionComparison?
    /// The part the last take retried, once it ended with a record, graded or not. Nil after a full run, a take that
    /// never anchored, or a change of song.
    public private(set) var lastRetrySection: Int?
    /// The running or last take had a stretch with no learned melody to go on, and the vocal model isn't ready, so that
    /// stretch was graded against the song's line straight from the mix. It clears once the model is ready, or when the
    /// next run begins.
    public var usesLiveLine: Bool { tookLiveLine && learner?.canLearn != true }
    /// The last take couldn't be saved, because this song's history file exists and couldn't be opened.
    public private(set) var lastTakeNotSaved = false
    /// The synced lyrics of the running or last take's song, when LRCLIB has them.
    public private(set) var lyricEntries: [LyricEntry] = []
    /// The lyric line being sung and the one after it, while a take runs.
    public private(set) var currentLine: String?
    public private(set) var nextLine: String?

    /// The learned melody the lane draws ahead of the playhead while a take runs, with the song times the take plays. It
    /// is set when the take begins, for a take that plays any stretch the melody has learned, and holds until the take
    /// ends. Nil otherwise, and then the lane draws the take's own line, as it does for a song with nothing learned.
    public private(set) var upcoming: UpcomingLine?

    @ObservationIgnored public var onEvent: ((TakeEvent) -> Void)?

    /// How far the running take's song time is behind the learned melody's, as the lane draws it: the stored song's time
    /// is the take's plus this, the way `LineAligner` gives its lag. It starts at 0, the song's clock, and moves toward
    /// `alignmentTarget` by at most `LiveAlignment.stepSeconds` a tick. It is what the lane shows and nothing else: the
    /// take is graded and saved with the shift measured over its whole line once it ends.
    @ObservationIgnored public private(set) var alignment = 0.0
    /// The newest estimate that agreed with the one before it, which `alignment` is moving toward.
    @ObservationIgnored public private(set) var alignmentTarget: Double?

    /// The storage ID of the song on screen once a whole-song listen has left none of it unlearned, apart from its last
    /// second. A listen that ended early, or a capture that broke partway, leaves parts unlearned, and the parts the
    /// learner is still working on aren't learned yet.
    public var learnedWholeSong: String? {
        guard let id = wholeListenSong, melodyTrack?.storageID == id, let melody, melody.remaining().isEmpty else {
            return nil
        }
        return id
    }

    /// Seconds Finish learning would play, run-ups and tails included, when the person can ask for it: Music has the
    /// song loaded, nothing is being learned from it, and the learner can learn. The listen panel counts down from the
    /// same number.
    public var finishLearningLeft: Double? {
        guard remainingToLearn != nil, let melody, let melodyTrack, nowPlaying?.storageID == melodyTrack.storageID,
            learner?.progress(for: melodyTrack.storageID) == nil
        else { return nil }
        let seconds = Self.listenSeconds(Self.finishingListens(for: melody), duration: melodyTrack.duration)
        return seconds > 0 ? seconds : nil
    }

    /// Whether the lane shows learned notes ahead of the playhead, which puts the playhead further left. It is decided
    /// when the take begins and holds for the whole take.
    public var drawsUpcoming: Bool { upcoming != nil }

    /// The parts of `report`'s song whose latest grade is from the mix and whose clean melody is on its way: the learner
    /// has excerpts waiting that cover the part, or the melody covers it already and the regrade that grades it again
    /// hasn't published, which is the case from the moment the learner finishes until then. A part the regrade tried and
    /// couldn't grade isn't waiting.
    public func partsCheckingCleanMelody(in report: TakeReport) -> Set<Int> {
        let song = report.track.storageID
        let waiting = learner?.progress(for: song)?.pending ?? []
        let covering = melodyTrack?.storageID == song ? melody : nil
        var parts = Set<Int>()
        for row in report.rows where row.melody == .mix && row.outcome != .notSung {
            let part = SongSpan(row.section.start, row.section.end)
            if SongSpans.length(SongSpans.intersect([part], waiting)) > 0 {
                parts.insert(row.id)
            } else if let covering, covering.covers(part), let take = row.take,
                !regradeSkipped.contains(Regrade.Key(take: take, section: row.id))
            {
                parts.insert(row.id)
            }
        }
        return parts
    }

    /// Seconds of the song on screen that aren't learned yet, when learning is possible and that is worth a listen.
    public var remainingToLearn: Double? {
        guard learner?.canLearn == true, let remaining = melody?.remainingSeconds, remaining >= LearnedMelody.minimumGapSeconds
        else { return nil }
        return remaining
    }

    /// Why a run ended, which decides how far the audio it heard can be trusted.
    private enum EndReason {
        /// The run played to its stop point.
        case reachedStop
        /// Highnote ended it: Stop, a quit, or an output change.
        case stopRequested
        case userPaused
        case trackChanged
        case musicQuit
        /// The tap couldn't hear Music, or couldn't be lined up with the song.
        case problem
    }

    private struct ActiveTake {
        var purpose: RunPurpose
        var track: TrackInfo
        /// Where Music landed, as it read back while paused.
        var landed: Double
        var playHost: Double
        /// The song position at which the take ends.
        var stopAt: Double
        var lastSinger: Double
        var lastTarget: Double
        var singerRaw: [PitchPoint] = []
        var targetRaw: [PitchPoint] = []
        var lastPoll: Double
        /// The latencies in force while the take was sung, sampled each tick until a stop is requested. A stop
        /// caused by a device change then keeps the old device's values.
        var inputLatency: Double
        var outputLatency: Double
        /// The tap has produced a nonzero sample this take, so a later stretch of silence is just the song.
        var heardAudio = false
        /// The song's history as it stood when the take began, nil for a song with none.
        var history: SongHistory?
        /// The song's learned melody as it stood when the run began, nil for a song with none.
        var melody: LearnedMelody?
        /// The tap's audio is kept for learning.
        var capturing = false
        /// A first listen hands its audio to the learner as it goes.
        var progressive = false
        /// The newest host time at which a poll saw Music playing this song.
        var lastConfirmedHost: Double
        var lastLearnPush = 0.0

        var kind: TakeKind? {
            if case .take(let kind) = purpose { return kind }
            return nil
        }
    }

    @ObservationIgnored private let player: any MusicPlayer
    @ObservationIgnored private unowned let audio: any TakeAudio
    @ObservationIgnored private let lyrics: any LyricsSource
    @ObservationIgnored private let store: SongHistoryStore?
    @ObservationIgnored private let learner: (any MelodyLearning)?
    @ObservationIgnored private let now: @MainActor () -> Double
    @ObservationIgnored private let sleep: @MainActor (Double) async -> Void
    @ObservationIgnored private var active: ActiveTake?
    @ObservationIgnored private var stopRequested = false
    /// The lyric lines with their text, from the running or last take's lyrics.
    @ObservationIgnored private var lyricLines: [(window: LineWindow, text: String)] = []
    @ObservationIgnored private var lyricsLookup: LyricsLookup?
    @ObservationIgnored private var lyricsDone = false
    /// Set by `stopNow()`, so a finishing take grades with the lyrics it has.
    @ObservationIgnored private var skipLyricsWait = false
    /// Tells a lookup that finishes late from the one this take started.
    @ObservationIgnored private var lyricsGeneration = 0
    /// The song `lyricEntries` belong to.
    @ObservationIgnored private var lyricsSong: String?
    /// The song `history` was last looked up for, found or not, so an idle app doesn't look again every refresh.
    @ObservationIgnored private var historySong: String?
    @ObservationIgnored private var historyGeneration = 0
    /// With nothing playing and no history on screen, the newest saved one is shown once.
    @ObservationIgnored private var triedMostRecent = false
    /// Songs whose history file exists but couldn't be read. Nothing is saved for them this session, so the file isn't
    /// replaced.
    @ObservationIgnored private var unavailableHistories: Set<String> = []
    /// The runs that follow the one going now, if it ends by reaching its stop point or as asked.
    @ObservationIgnored private var queued: [RunPurpose] = []
    /// The song the queued runs are for.
    @ObservationIgnored private var queuedTrack: TrackInfo?
    /// Where the take that "Sing now instead" starts from, which a whole-song listen stands in for.
    @ObservationIgnored private var requestedStart = 0.0
    /// The queue was just set by `singNowInstead`, so the listen it stops doesn't clear it.
    @ObservationIgnored private var singNowPending = false
    /// The seconds the queued finishing listens cover, and how many are done.
    @ObservationIgnored private var finishTotal = 0.0
    @ObservationIgnored private var finishDone = 0.0
    @ObservationIgnored private var melodyGeneration = 0
    /// Results that were tried and couldn't be graded against the melody, such as a take whose readings are gone, so a
    /// later pass doesn't load them again. The report reads it to stop saying a part is being checked.
    private var regradeSkipped: Set<Regrade.Key> = []
    /// The regrade that is running, which another request waits for rather than starting a second.
    @ObservationIgnored private var regradeTask: Task<Void, Never>?
    @ObservationIgnored private var regradeWanted = false
    /// The write of a regraded history, which a take's own write waits for so the two never race.
    @ObservationIgnored private var regradeSave: Task<Void, Never>?
    /// How many takes' readings regrading has asked for.
    @ObservationIgnored private(set) var regradeLoads = 0
    /// The learner was asked to load its models for the run that is starting or running, so it is told when the run ends.
    @ObservationIgnored private var learnerPrepared = false
    /// The take that began last has a stretch graded against the line from the mix because the vocal model wasn't ready.
    private var tookLiveLine = false
    /// The detached work of the regrade pass that is running, so a run that begins can cancel it.
    @ObservationIgnored private var regradeWork: Task<RegradeOutcome, Never>?
    /// Loads a take's readings for a regrade. Tests replace it to hold a pass in the middle of its work.
    @ObservationIgnored var tracksLoader: @Sendable (UUID, TrackInfo) async -> TakeTracks?
    /// The estimate of the take's alignment that is being worked out off the main actor, nil when none is.
    @ObservationIgnored private(set) var estimateTask: Task<Void, Never>?
    /// The newest estimate's task, still set once it has finished or its take has ended.
    @ObservationIgnored private var latestEstimate: Task<Void, Never>?
    /// Lines a take's recent line up with a melody: the line, the melody, the threshold, and the song times to use.
    /// Tests replace it to hold an estimate in flight.
    @ObservationIgnored var alignEstimator: @Sendable ([SongPoint], LearnedMelody, Double, Double, Double) async -> Alignment? =
        { line, melody, threshold, from, to in
            LineAligner.align(
                line, to: melody, threshold: threshold, from: from, to: to, minimumFrames: LiveAlignment.minimumFrames)
        }
    /// Tells an estimate that lands after its take ended from the one the next take is waiting for.
    @ObservationIgnored private var estimateGeneration = 0
    /// The newest estimate this take, accepted or not.
    @ObservationIgnored private(set) var previousEstimate: Double?
    @ObservationIgnored private var lastEstimateHost = 0.0

    public init(
        player: any MusicPlayer, audio: any TakeAudio, lyrics: any LyricsSource, store: SongHistoryStore? = nil,
        learner: (any MelodyLearning)? = nil,
        now: @escaping @MainActor () -> Double = { HostClock.now() },
        sleep: @escaping @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.player = player
        self.audio = audio
        self.lyrics = lyrics
        self.store = store
        self.learner = learner
        self.now = now
        self.sleep = sleep
        tracksLoader = { [store] take, track in store?.loadTracks(take: take, track: track) }
        learner?.onLearned = { [weak self] track, melody, _ in
            self?.learned(track, melody)
        }
    }

    /// A song's melody has grown. The one on screen shows it, and the takes graded against the mix in the parts it
    /// covers now are graded again.
    private func learned(_ track: TrackInfo, _ melody: LearnedMelody) {
        guard melodyTrack?.storageID == track.storageID else { return }
        self.melody = melody
        requestRegrade()
    }

    /// Plays the song from `start` to its end. A start that isn't a time in the song is moved into it.
    public func startFullRun(from requested: Double = 0) async {
        guard phase == .idle else { return }
        dropQueuedRuns()
        let start = requested.isFinite ? min(max(requested, 0), SongHistory.maxSeconds) : 0
        await begin(
            purpose: .take(.fullRun(from: start)), expect: nil, startAt: start,
            stopAt: { $0.duration - Self.endMarginSeconds }, allowLearnFirst: true)
    }

    /// Plays one part of the song again: a run-up of `preRollSeconds` before it, and `retryTailSeconds` of song heard
    /// past its end, never past the end of the song. Music has to have the same song loaded.
    public func retry(section index: Int) async {
        guard phase == .idle, let history, history.sections.indices.contains(index) else { return }
        dropQueuedRuns()
        let section = history.sections[index]
        await begin(
            purpose: .take(.retry(section: index)), expect: history.track,
            startAt: max(0, section.start - Self.preRollSeconds),
            stopAt: { min(section.end + Self.retryTailSeconds + audio.outputLatency, $0.duration - Self.endMarginSeconds) },
            allowLearnFirst: false)
    }

    /// A run the person asked for isn't followed by a run that was queued before it.
    private func dropQueuedRuns() {
        queued = []
        queuedTrack = nil
        singNowPending = false
    }

    /// Stops the running listen and starts a full take from where the person asked to start. Music never starts on
    /// its own: the take begins once the listen has paused it.
    public func singNowInstead() {
        guard phase == .running, case .listen? = purpose, let track else { return }
        requestStop()
        queued = [.take(.fullRun(from: requestedStart))]
        queuedTrack = track
        singNowPending = true
    }

    /// Plays the parts of the song that aren't learned yet, one listen after another. Each listen starts when the one
    /// before it has reached its own end.
    public func finishLearning() async {
        guard phase == .idle, let melody, let melodyTrack, learner?.canLearn == true else { return }
        let spans = Self.finishingListens(for: melody)
        guard !spans.isEmpty else { return }
        queued = spans.map { .listen($0) }
        queuedTrack = melodyTrack
        requestedStart = 0
        finishTotal = Self.listenSeconds(spans, duration: melodyTrack.duration)
        finishDone = 0
        await startNextQueuedRun()
    }

    /// The listens that learn what is left of a song: its unlearned parts, with parts that are closer together than a
    /// listen's run-up and tail in one listen, so no listen's window overlaps the next one's and plays a stretch twice.
    static func finishingListens(for melody: LearnedMelody) -> [SongSpan] {
        var spans: [SongSpan] = []
        for gap in melody.remaining() {
            if let last = spans.last, gap.start - last.end < 2 * listenRunUpSeconds {
                spans[spans.count - 1].end = gap.end
            } else {
                spans.append(gap)
            }
        }
        return spans
    }

    /// How many seconds the listens over `spans` play: each one's whole window, from its run-up to the end of its tail.
    static func listenSeconds(_ spans: [SongSpan], duration: Double) -> Double {
        spans.reduce(0) {
            let window = listenWindow($1, duration: duration)
            return $0 + max(0, window.stop - window.start)
        }
    }

    /// Starts the next queued run, when nothing is running. The app calls it after each run ends.
    public func startNextQueuedRun() async {
        guard phase == .idle, !queued.isEmpty else { return }
        let next = queued.removeFirst()
        let expect = queuedTrack
        switch next {
        case .take(.fullRun(let start)):
            await begin(
                purpose: next, expect: expect, startAt: start, stopAt: { $0.duration - Self.endMarginSeconds },
                allowLearnFirst: false)
        case .listen:
            await begin(purpose: next, expect: expect, startAt: 0, stopAt: { _ in 0 }, allowLearnFirst: false)
        case .take(.retry):
            queued = []
        }
    }

    /// Where a listen over `span` starts and stops in the tap's frame: 12 s before the span when it doesn't begin the
    /// song, and 12 s after it, never closer to the end of the song than a take stops.
    static func listenWindow(_ span: SongSpan, duration: Double) -> (start: Double, stop: Double) {
        (
            span.start > 0 ? max(0, span.start - listenRunUpSeconds) : 0,
            min(span.end + listenRunUpSeconds, duration - endMarginSeconds)
        )
    }

    /// Asks the running take to end at the next tick, with `problem` as the reason when there is one. Runs queued
    /// behind it are dropped.
    public func requestStop(because problem: TakeProblem? = nil) {
        stopRequested = true
        dropQueuedRuns()
        if let problem { self.problem = problem }
    }

    /// Ends the run now if one is running, pausing Music, and drops the runs queued behind it. It doesn't wait for
    /// lyrics that are still on their way, so a quit isn't held up: the take is graded with whatever has arrived. A
    /// take that is already finishing stops waiting for them.
    public func stopNow() async {
        dropQueuedRuns()
        if phase == .running || phase == .finishing { skipLyricsWait = true }
        await finish(reason: .stopRequested, pauseMusic: true)
    }

    /// Reads which song Music has loaded, when Highnote is allowed to ask.
    /// With a history store, it also shows the report for that song, or for the newest saved one when nothing is
    /// playing.
    public func refreshIdle() async {
        guard phase == .idle else { return }
        let current = await player.access()
        access = current
        nowPlaying = current == .allowed ? try? await player.status().track : nil
        await showHistory(for: nowPlaying)
        await refreshMelody(for: nowPlaying ?? history?.track)
        requestRegrade()
    }

    /// Shows the learned melody of `track`, unless it is on screen already. A melody that lands after another
    /// lookup or a run began is dropped.
    private func refreshMelody(for track: TrackInfo?) async {
        guard let learner, let track, melodyTrack?.storageID != track.storageID else { return }
        melodyGeneration += 1
        let generation = melodyGeneration
        let load = await learner.loadMelody(for: track)
        guard generation == melodyGeneration, phase == .idle else { return }
        melodyTrack = track
        if case .found(let found) = load { melody = found } else { melody = nil }
    }

    /// The readings of a take, from this session's last one or from disk, for a plot.
    public func tracks(for take: UUID) async -> TakeTracks? {
        if let record = lastRecord, record.id == take { return TakeTracks(singer: record.singer, target: record.target) }
        guard let store, let track = history?.track else { return nil }
        return await Task.detached { store.loadTracks(take: take, track: track) }.value
    }

    private func showHistory(for playing: TrackInfo?) async {
        guard let store else { return }
        historyGeneration += 1
        let generation = historyGeneration
        let loaded: SongHistory?
        if let playing {
            triedMostRecent = false
            guard playing.storageID != historySong else { return }
            loaded = await Task.detached { store.load(playing) }.value
        } else {
            guard history == nil, !triedMostRecent else { return }
            triedMostRecent = true
            loaded = await Task.detached { store.mostRecent() }.value
        }
        // A newer refresh, or a take that began since, has the last word.
        guard generation == historyGeneration, phase == .idle else { return }
        historySong = loaded?.track.storageID ?? playing?.storageID
        lastComparison = nil
        lastRetrySection = nil
        lastTakeNotSaved = false
        publish(loaded)
        if let loaded {
            // A history that opened can be saved to again.
            unavailableHistories.remove(loaded.track.storageID)
            startLyricsLookup(for: loaded.track)
        }
    }

    /// Makes `history` the one on screen, with a report of its newest outcomes.
    private func publish(_ history: SongHistory?) {
        self.history = history
        report = history.map {
            TakeReport(history: $0, lyricEntries: lyricsSong == $0.track.storageID ? lyricEntries : [])
        }
    }

    /// Starts a run and leaves it running, or leaves the controller idle with the reason in `problem`. A run that
    /// doesn't start also drops the runs queued after it.
    private func begin(
        purpose: RunPurpose, expect: TrackInfo?, startAt: Double, stopAt: (TrackInfo) -> Double, allowLearnFirst: Bool
    ) async {
        guard phase == .idle else { return }
        guard await beginRun(
            purpose: purpose, expect: expect, startAt: startAt, stopAt: stopAt, allowLearnFirst: allowLearnFirst)
        else {
            queued = []
            queuedTrack = nil
            singNowPending = false
            self.purpose = nil
            resetAlignment()
            learner?.setYielding(false)
            endLearnerRun()
            // A regrade that this run's start cancelled is picked up again.
            requestRegrade()
            return
        }
    }

    /// Tells the learner that the run it was prepared for has ended, so it lets go of the models once nothing else
    /// is waiting. A run that handed it audio has closed it already, and this changes nothing.
    private func endLearnerRun() {
        guard learnerPrepared else { return }
        learnerPrepared = false
        learner?.runEnded()
    }

    /// Closes the mic and the tap, and with them the mute, and drops any audio the tap kept.
    private func closeAudio() {
        audio.stopListening()
        _ = audio.takeCapture()
    }

    /// Returns whether the run is running.
    private func beginRun(
        purpose requested: RunPurpose, expect: TrackInfo?, startAt: Double, stopAt: (TrackInfo) -> Double,
        allowLearnFirst: Bool
    ) async -> Bool {
        problem = nil
        stopRequested = false
        skipLyricsWait = false
        wholeListenSong = nil
        tookLiveLine = false
        resetAlignment()
        // A regrade that is still reading takes is redone after the run, and shouldn't compete with the lane for the
        // machine.
        regradeWork?.cancel()
        // A history lookup that began before the take must not land on top of what the take saves.
        historyGeneration += 1
        melodyGeneration += 1
        // Nothing on screen about an earlier take may read as this one's result.
        lastComparison = nil
        lastRetrySection = nil
        lastTakeNotSaved = false
        // Whether a `play` this run sent may still be playing, so every way out of here pauses Music.
        var musicMayBePlaying = false
        do {
            phase = .waitingForPermission
            try await player.requestAccess()
            guard !stopRequested else {
                phase = .idle
                return false
            }

            phase = .preparing
            var status = try await player.status()
            guard let track = status.track, track.duration.isFinite, track.duration > 10 else { throw TakeProblem.noSong }
            if let expect, track.storageID != expect.storageID { throw TakeProblem.differentSong(expect.title) }
            startLyricsLookup(for: track)
            let priorHistory = await historyForTake(of: track)
            guard !stopRequested else {
                phase = .idle
                return false
            }
            let load = await learner?.loadMelody(for: track)
            guard !stopRequested else {
                phase = .idle
                return false
            }
            melodyTrack = track
            if case .found(let found)? = load { melody = found } else { melody = nil }
            let canLearn = learner?.canLearn == true
            if !canLearn { learner?.requestModel() }
            // A listen that can't learn would only mute Music.
            if case .listen = requested, !canLearn { throw TakeProblem.vocalModelNotReady }

            // A start past the end of the song, as from `-takeStartSeconds`, plays the last few seconds instead, so
            // Music never reaches the end of the song under a run.
            let latestStart = track.duration - Self.minimumPlayableSeconds
            var purpose = requested
            var window: (start: Double, stop: Double)
            switch purpose {
            case .take: window = (startAt, stopAt(track))
            case .listen(let span): window = Self.listenWindow(span, duration: track.duration)
            }
            // The first take on a song that isn't learned yet is a silent listen of the whole song.
            if allowLearnFirst, case .take(.fullRun) = purpose, canLearn, case .missing? = load {
                requestedStart = min(max(startAt, 0), latestStart)
                purpose = .listen(SongSpan(0, track.duration))
                window = Self.listenWindow(SongSpan(0, track.duration), duration: track.duration)
            }
            let start = min(max(window.start, 0), latestStart)
            let stop = window.stop
            let isListen = if case .listen = purpose { true } else { false }
            let melodyAtStart = melody
            // The last second of a song isn't learned from a run that has a melody to go on, as `remaining()` says.
            let toLearn = Self.unlearned(SongSpan(start, stop), by: melodyAtStart, duration: track.duration)
            // A take that can't learn is graded against the line from the mix where the melody doesn't reach, and says so.
            if !isListen, learner != nil, !canLearn {
                let stretch = Self.gradedStretch(of: purpose, window: SongSpan(start, stop), history: priorHistory)
                tookLiveLine = !Self.unlearned(stretch, by: melodyAtStart, duration: track.duration).isEmpty
            }
            let capturing = canLearn && load != .unreadable && (isListen || !toLearn.isEmpty)
            let progressive = capturing && isListen && melodyAtStart == nil
            if capturing {
                learner?.prepare()
                learnerPrepared = true
            }
            learner?.setYielding(!isListen)

            // A stopped player has no process to tap and nothing to seek in. Playing briefly gives it both.
            if status.state == .stopped {
                musicMayBePlaying = true
                try await player.play()
                status = try await waitForState(.playing)
            }
            if status.state != .paused {
                try await player.pause()
                musicMayBePlaying = false
                status = try await waitForState(.paused)
            }

            // The new tap must see nothing before `play`, so wait for Music's output to stop.
            let outputDeadline = now() + Self.outputStopWaitSeconds
            while audio.musicIsOutputting && now() < outputDeadline {
                await sleep(Self.stateStepSeconds)
            }

            try await player.seek(to: start)
            let landed = try await player.status().position ?? start
            // Music landing at or past where the run would stop leaves nothing to play.
            guard landed.isFinite, landed < stop else { throw TakeProblem.musicFailed(0) }

            // A stop requested so far, such as a quit, leaves Music paused and the mic closed.
            guard !stopRequested else {
                phase = .idle
                return false
            }
            self.purpose = purpose
            // The lane draws the learned notes ahead of the playhead when the take plays any stretch the melody has. It is
            // decided before the tap opens, since the lane is on screen from then, so the playhead never moves.
            if !isListen, let melodyAtStart,
                !SongSpans.intersect(melodyAtStart.learned, [SongSpan(landed, stop)]).isEmpty
            {
                upcoming = UpcomingLine(melody: melodyAtStart, songRange: landed...stop, threshold: MelodyLine.threshold)
            }
            if isListen {
                try await audio.startSilentListening(capture: capturing)
            } else {
                try await audio.startListening(capture: capturing)
            }
            guard !stopRequested else {
                closeAudio()
                phase = .idle
                return false
            }

            let playHost = now()
            musicMayBePlaying = true
            try await player.play()
            guard !stopRequested else {
                try? await player.pause()
                closeAudio()
                phase = .idle
                return false
            }
            active = ActiveTake(
                purpose: purpose, track: track, landed: landed, playHost: playHost, stopAt: stop,
                lastSinger: playHost, lastTarget: playHost, lastPoll: playHost, inputLatency: audio.inputLatency,
                outputLatency: audio.outputLatency, history: priorHistory, melody: melodyAtStart, capturing: capturing,
                progressive: progressive, lastConfirmedHost: playHost)
            self.track = track
            clock = nil
            heardSong = nil
            listenProgress = nil
            lastEstimateHost = playHost
            phase = .running
            return true
        } catch {
            closeAudio()
            if musicMayBePlaying { try? await player.pause() }
            problem = Self.problem(for: error)
            phase = .idle
            return false
        }
    }

    /// The stretch of the song a take is graded over: the part a retry plays, else everything the take plays.
    private static func gradedStretch(of purpose: RunPurpose, window: SongSpan, history: SongHistory?) -> SongSpan {
        if case .take(.retry(let index)) = purpose, let sections = history?.sections, sections.indices.contains(index) {
            return SongSpan(sections[index].start, sections[index].end)
        }
        return window
    }

    /// The parts of `span` that `melody` hasn't learned and a run can still learn, which leaves the last second of the
    /// song alone.
    private static func unlearned(_ span: SongSpan, by melody: LearnedMelody?, duration: Double) -> [SongSpan] {
        SongSpans.gaps(
            in: SongSpan(span.start, min(span.end, duration - LearnedMelody.unlearnedTailSeconds)),
            learned: melody?.learned ?? [], minimum: 0.5)
    }

    /// The history a take on `track` adds to: the one on screen when it is this song's, else the one on disk.
    private func historyForTake(of track: TrackInfo) async -> SongHistory? {
        if let history, history.track.storageID == track.storageID { return history }
        guard let store else { return nil }
        switch await Task.detached(operation: { store.read(track) }).value {
        case .found(let found):
            unavailableHistories.remove(track.storageID)
            return found
        case .missing: return nil
        case .unreadable:
            unavailableHistories.insert(track.storageID)
            return nil
        }
    }

    /// Looks the song's lyrics up while Music gets ready. A lookup that finishes after another has started is dropped.
    /// The lines of the song a lookup is repeated for stay until the new answer comes.
    private func startLyricsLookup(for track: TrackInfo) {
        lyricsGeneration += 1
        let generation = lyricsGeneration
        lyricsLookup = nil
        lyricsDone = false
        if lyricsSong != track.storageID {
            lyricsSong = track.storageID
            lyricEntries = []
            lyricLines = []
        }
        Task {
            let lookup = await lyrics.lyrics(for: track)
            guard generation == lyricsGeneration else { return }
            lyricsLookup = lookup
            if case .found(_, let synced)? = lookup {
                lyricEntries = SyncedLyrics.parse(synced).entries
                lyricLines = SongSections.lyricLines(lyricEntries, duration: track.duration)
                // The report on screen, when it is this song's, gets its line labels.
                if report?.track.storageID == track.storageID { report?.lyricEntries = lyricEntries }
            }
            lyricsDone = true
        }
    }

    private static func problem(for error: any Error) -> TakeProblem {
        if let problem = error as? TakeProblem { return problem }
        switch error as? MusicPlayerError {
        case .notRunning: return .musicNotRunning
        case .notAllowed: return .controlDenied
        case .failed(let number): return .musicFailed(number)
        case nil: return .musicFailed(0)
        }
    }

    /// Polls until the player reports `state`. A player that doesn't get there in time is a Music failure.
    private func waitForState(_ state: PlayerState) async throws -> PlayerStatus {
        let deadline = now() + Self.stateWaitSeconds
        while true {
            let status = try await player.status()
            if status.state == state { return status }
            guard now() < deadline else { throw TakeProblem.musicFailed(0) }
            await sleep(Self.stateStepSeconds)
        }
    }

    public func tick() async {
        guard phase == .running else { return }
        if !stopRequested {
            active?.inputLatency = audio.inputLatency
            active?.outputLatency = audio.outputLatency
        }
        guard let take = active else { return }
        collect()
        if stopRequested {
            await finish(reason: .stopRequested, pauseMusic: true)
            return
        }
        if case .listen = take.purpose, learner?.canLearn != true {
            problem = .vocalModelNotReady
            await finish(reason: .problem, pauseMusic: true)
            return
        }
        if audio.tapTimes?.leadingZeroSeconds != nil { active?.heardAudio = true }
        // Silence before any audio has arrived means the tap can't hear Music. After that it's the song.
        if audio.tapLooksSilent, active?.heardAudio != true {
            problem = .noMusicAudio
            await finish(reason: .problem, pauseMusic: true)
            return
        }

        let current = now()
        guard let clock else {
            if let times = audio.tapTimes, times.segmentStart >= take.playHost - Self.anchorTolerance {
                let anchored = SongClock(anchorTapHost: times.segmentStart, anchorSong: take.landed)
                clock = anchored
                if take.capturing { audio.armCapture(fromHost: times.segmentStart) }
                onEvent?(.anchored(tapHost: times.segmentStart, song: take.landed, duration: take.track.duration))
            } else if current - take.playHost > Self.anchorTimeout {
                let heardNothing = audio.tapTimes.map { $0.newest < take.playHost } ?? true
                problem = heardNothing ? .noMusicAudio : .couldNotSync
                await finish(reason: .problem, pauseMusic: true)
            }
            return
        }

        // The listener hears nothing of the run until the audio has crossed the output's latency, so the position and the
        // lyric lines start where the run does.
        let heard = max(clock.heardSong(now: current, outputLatency: audio.outputLatency), take.landed)
        heardSong = heard
        let currentIndex = lyricLines.firstIndex { $0.window.start <= heard && heard < $0.window.end }
        currentLine = currentIndex.map { lyricLines[$0].text }
        nextLine = lyricLines.first { $0.window.start > heard && $0.window.start - heard <= Self.nextLineSeconds }?.text
        if clock.song(tapHost: current) >= take.stopAt {
            await finish(reason: .reachedStop, pauseMusic: true)
            return
        }
        updateListen(take, clock: clock, heard: heard, current: current)
        updateAlignment(take, clock: clock, heard: heard, current: current)

        if current - take.lastPoll >= Self.pollInterval {
            active?.lastPoll = current
            do {
                let status = try await player.status()
                if let position = status.position, let host = status.positionHostTime,
                    let roundTrip = status.positionRoundTrip
                {
                    onEvent?(.position(hostTime: host, roundTrip: roundTrip, song: position))
                }
                // A pause leaves Music quiet, so the take ends without another pause. When the song ends, Music goes on
                // into the next track, and the `play` this app sent is what is still sounding, so a track that
                // changes within `songEndWindowSeconds` of the end is paused. A change earlier than that is the user
                // skipping, who chose the next track, so it plays on.
                let changedSong = status.track.map { $0.storageID != take.track.storageID } ?? false
                if status.state == .playing && !changedSong { active?.lastConfirmedHost = current }
                if status.state != .playing || changedSong {
                    let songEnded =
                        clock.song(tapHost: current) >= take.track.duration - Self.songEndWindowSeconds
                    await finish(
                        reason: changedSong ? .trackChanged : .userPaused,
                        pauseMusic: changedSong && songEnded && status.state == .playing)
                }
            } catch MusicPlayerError.notRunning {
                await finish(reason: .musicQuit, pauseMusic: false)
            } catch {
                // A poll that fails is skipped.
            }
        }
    }

    /// While a take draws learned notes ahead of the playhead, moves the alignment a step toward the newest estimate, and
    /// once a poll interval asks for a new one, made from the take's own line over its last 20 s. The estimate is worked
    /// out off the main actor, one at a time. It sets the target when it agrees with the estimate before it.
    private func updateAlignment(_ take: ActiveTake, clock: SongClock, heard: Double, current: Double) {
        guard let upcoming else { return }
        alignment = LiveAlignment.eased(alignment, toward: alignmentTarget)
        guard estimateTask == nil, current - lastEstimateHost >= Self.pollInterval else { return }
        lastEstimateHost = current
        let window = LiveAlignment.estimateWindow(landed: take.landed, heard: heard)
        let line = Self.songLine(take.targetRaw, clock: clock, from: window.from, to: window.to)
        guard line.count >= LiveAlignment.minimumFrames else { return }
        let melody = upcoming.melody
        let threshold = upcoming.threshold
        let generation = estimateGeneration
        let estimate = alignEstimator
        let work = Task.detached(priority: .utility) {
            await estimate(line, melody, threshold, window.from, window.to)
        }
        let task = Task { [weak self] in
            let found = await work.value
            self?.estimated(found, generation: generation)
        }
        estimateTask = task
        latestEstimate = task
    }

    /// An estimate has come back. One from a take that has ended since is dropped.
    private func estimated(_ found: Alignment?, generation: Int) {
        guard generation == estimateGeneration else { return }
        estimateTask = nil
        guard let found else { return }
        if let accepted = LiveAlignment.accepted(found.lag, previous: previousEstimate) { alignmentTarget = accepted }
        previousEstimate = found.lag
    }

    /// Returns once the newest estimate of the alignment has come back, even one that was dropped.
    func waitForEstimate() async {
        await latestEstimate?.value
    }

    /// The readings of a line in the tap's host time that fall in the song times `from` to `to`, in the song's time. The
    /// line only grows at its end, so its start is found by bisection.
    private static func songLine(_ line: [PitchPoint], clock: SongClock, from: Double, to: Double) -> [SongPoint] {
        let start = clock.tapHost(song: from)
        var low = 0
        var high = line.count
        while low < high {
            let middle = (low + high) / 2
            if line[middle].time >= start { high = middle } else { low = middle + 1 }
        }
        var result: [SongPoint] = []
        for point in line[low...] {
            let song = clock.song(tapHost: point.time)
            if song >= to { break }
            result.append(SongPoint(song: song, midi: point.midi))
        }
        return result
    }

    /// Forgets the live alignment of the take that ended, drops an estimate that is still being worked out, and stops
    /// drawing learned notes.
    private func resetAlignment() {
        estimateGeneration += 1
        estimateTask?.cancel()
        estimateTask = nil
        alignment = 0
        alignmentTarget = nil
        previousEstimate = nil
        upcoming = nil
    }

    /// While a listen runs, how far it has got, and a first listen's audio so far goes to the learner.
    private func updateListen(_ take: ActiveTake, clock: SongClock, heard: Double, current: Double) {
        guard case .listen(let span) = take.purpose else { return }
        let duration = take.track.duration
        if take.purpose.isFinishingListen(duration: duration) {
            // The listen counts from its run-up to the end of its tail, which is the time it plays.
            let window = Self.listenWindow(span, duration: duration)
            let done = finishDone + min(max(heard - window.start, 0), max(0, window.stop - window.start))
            listenProgress = ListenProgress(
                heard: done, total: max(finishTotal, Self.listenSeconds([span], duration: duration)), finishing: true)
        } else {
            listenProgress = ListenProgress(heard: min(max(heard, 0), duration), total: duration, finishing: false)
        }
        guard take.progressive, let learner, current - take.lastLearnPush >= Self.learnPushSeconds,
            let times = audio.captureTimes,
            let usable = Self.usableSpan(take, clock: clock, times: times, trustedHost: times.end, reachedSongEnd: false)
        else { return }
        active?.lastLearnPush = current
        learner.learnSoFar(HeardAudio(capture: audio.liveCapture, clock: clock, usable: usable), track: take.track)
    }

    /// The stretch of the song a run heard well. `trustedHost` is the tap host time up to which Music is known to
    /// have been playing the song. A capture that broke before the end of the song has audio only up to the break,
    /// even when the run played to the end.
    private static func usableSpan(
        _ take: ActiveTake, clock: SongClock, times: CaptureTimes, trustedHost: Double, reachedSongEnd: Bool
    ) -> SongSpan? {
        HeardSpan.usable(
            landed: take.landed, firstSound: times.firstSound.map { clock.song(tapHost: $0) },
            end: clock.song(tapHost: times.end), silenceFrom: times.silenceFrom.map { clock.song(tapHost: $0) },
            trustedUntil: clock.song(tapHost: trustedHost), reachedSongEnd: reachedSongEnd && !times.sealed,
            duration: take.track.duration)
    }

    /// Appends the readings newer than the last ones collected, the way the session trace does.
    private func collect() {
        guard let take = active else { return }
        let snapshot = audio.snapshot(since: min(take.lastSinger, take.lastTarget))
        let singer = snapshot.singer.filter { $0.time > take.lastSinger }
        let target = snapshot.target.filter { $0.time > take.lastTarget }
        active?.singerRaw.append(contentsOf: singer)
        active?.targetRaw.append(contentsOf: target)
        if let last = singer.last { active?.lastSinger = last.time }
        if let last = target.last { active?.lastTarget = last.time }
    }

    private func finish(reason: EndReason, pauseMusic: Bool) async {
        guard phase == .running else { return }
        phase = .finishing
        let finishHost = now()
        endLane(reason: reason, finishHost: finishHost)

        if pauseMusic { try? await player.pause() }
        await sleep(Self.settleSeconds)
        collect()

        let times = audio.tapTimes
        let status = try? await player.status()
        let pausedPosition = status?.state == .paused ? status?.position : nil
        if let clock {
            let tapHost = times?.newest ?? now()
            onEvent?(
                .ended(
                    tapHost: tapHost, song: clock.song(tapHost: tapHost), pausedPosition: pausedPosition,
                    leadingZeroSeconds: times?.leadingZeroSeconds))
        }

        // The tap closes here, and a muted one stops muting with it.
        audio.stopListening()
        let captureTimes = audio.captureTimes
        let capture = audio.takeCapture()
        if let clock, let take = active {
            let target = take.targetRaw.map { SongPoint(song: clock.song(tapHost: $0.time), midi: $0.midi) }
            let alignment = await alignRun(target, take: take, tapHost: finishHost)
            let reachedSongEnd =
                reason == .reachedStop && take.stopAt >= take.track.duration - Self.endMarginSeconds - 0.01
            learnFromRun(
                take, clock: clock, reason: reason, finishHost: finishHost, reachedSongEnd: reachedSongEnd,
                times: captureTimes, capture: capture, alignment: alignment?.lag ?? 0)

            switch take.purpose {
            case .listen(let span):
                // A listen makes no record and no history.
                if reason == .reachedStop { finishDone += Self.listenSeconds([span], duration: take.track.duration) }
                if span.start == 0, reachedSongEnd { wholeListenSong = take.track.storageID }
            case .take(let kind):
                let inputLatency = take.inputLatency
                let outputLatency = take.outputLatency
                let singer = take.singerRaw.map {
                    SongPoint(
                        song: clock.song(singerHost: $0.time, inputLatency: inputLatency, outputLatency: outputLatency),
                        midi: $0.midi)
                }
                let record = TakeRecord(
                    id: UUID(), date: Date(), kind: kind, track: take.track, clock: clock,
                    songStart: take.landed, songEnd: target.last?.song ?? take.landed, inputLatency: inputLatency,
                    outputLatency: outputLatency, singer: singer, target: target)
                lastRecord = record
                // A song with a history keeps its parts, so the lyrics only label them and aren't waited for.
                if take.history == nil { await waitForLyricsLookup() }
                let updated = addToHistory(record, to: take.history, melody: take.melody, alignment: alignment?.lag)
                lastTakeNotSaved = unavailableHistories.contains(updated.track.storageID)
                await persist(updated, tracks: TakeTracks(singer: singer, target: target), take: record.id)
                historySong = updated.track.storageID
                publish(updated)
                if case .retry(let section) = record.kind {
                    lastRetrySection = section
                    // A retry that stopped before its part ended has no result, and the newest one is some earlier take's.
                    if let comparison = updated.comparison(section: section), comparison.latestTake == record.id {
                        lastComparison = comparison
                    }
                }
            }
        }

        // The runs queued after this one go on only when it reached its own end, or Highnote ended it to start them.
        if reason != .reachedStop && !singNowPending {
            queued = []
            queuedTrack = nil
        }
        singNowPending = false
        learner?.setYielding(false)
        endLearnerRun()
        active = nil
        clock = nil
        purpose = nil
        listenProgress = nil
        resetAlignment()
        phase = .idle
        // A melody that grew while the run went on may cover parts that were graded against the mix, and a regrade that
        // the run cancelled is picked up again.
        requestRegrade()
    }

    /// Stops what the lane and the window show of the song, which plays no further: the position and the lyric lines go,
    /// and the learned notes ahead of the playhead end where the audio the run can vouch for does. The playhead stays
    /// where it is, so nothing moves. A take that reached its stop already ends there.
    private func endLane(reason: EndReason, finishHost: Double) {
        heardSong = nil
        currentLine = nil
        nextLine = nil
        guard let clock, let take = active, var line = upcoming else { return }
        let ends = clock.song(tapHost: Self.trustedHost(reason: reason, finishHost: finishHost, take: take))
        let range = line.songRange
        line.songRange = range.lowerBound...max(range.lowerBound, min(range.upperBound, ends))
        upcoming = line
    }

    /// The tap host time up to which the audio the run heard is trusted: where Highnote stopped it, or the last time a
    /// poll saw Music playing the song when something else ended it.
    private static func trustedHost(reason: EndReason, finishHost: Double, take: ActiveTake) -> Double {
        switch reason {
        case .reachedStop, .stopRequested, .problem: finishHost
        case .userPaused, .trackChanged, .musicQuit: take.lastConfirmedHost
        }
    }

    /// Lines the run's own line on the mix up with the learned melody the song had when the run began, off the main
    /// actor, and tells the session trace, which also hears when no lag could be trusted. Nil without a melody, or
    /// without a lag that can be trusted.
    private func alignRun(_ target: [SongPoint], take: ActiveTake, tapHost: Double) async -> Alignment? {
        guard let melody = take.melody else { return nil }
        let threshold = MelodyLine.threshold
        let landed = take.landed
        let found = await Task.detached(priority: .utility) {
            Regrade.alignment(of: target, landed: landed, to: melody, threshold: threshold)
        }.value
        onEvent?(
            .aligned(
                tapHost: tapHost, lag: found.alignment?.lag, frames: found.alignment?.frames ?? found.readings,
                cents: found.alignment?.cents))
        return found.alignment
    }

    /// Hands what the run heard to the learner: the stretches of its usable span that aren't learned yet. The audio
    /// is trusted up to where Highnote stopped it, or up to the last time a poll saw Music playing the song when
    /// something else ended it.
    private func learnFromRun(
        _ take: ActiveTake, clock: SongClock, reason: EndReason, finishHost: Double, reachedSongEnd: Bool,
        times: CaptureTimes?, capture: TapCapture?, alignment: Double
    ) {
        guard take.capturing, let learner else { return }
        let trustedHost = Self.trustedHost(reason: reason, finishHost: finishHost, take: take)
        let usable = times.flatMap {
            Self.usableSpan(take, clock: clock, times: $0, trustedHost: trustedHost, reachedSongEnd: reachedSongEnd)
        }
        var fromTake = false
        if case .take = take.purpose { fromTake = true }
        guard let usable else {
            // A first listen has been handing audio over, and nothing is left to learn from it.
            if take.progressive {
                learner.learn(
                    HeardAudio(capture: capture, clock: clock, usable: SongSpan(0, 0)), toLearn: [],
                    track: take.track, alignment: 0, fromTake: false)
            }
            return
        }
        let toLearn =
            take.melody.map {
                SongSpans.gaps(
                    in: SongSpan(usable.start, min(usable.end, take.track.duration - LearnedMelody.unlearnedTailSeconds)),
                    learned: $0.learned, minimum: 0.5)
            } ?? [usable]
        learner.learn(
            HeardAudio(capture: capture, clock: clock, usable: usable), toLearn: toLearn, track: take.track,
            alignment: alignment, fromTake: fromTake)
    }

    /// Gives a lookup that is still running a few seconds to finish before the take is graded without lyrics.
    private func waitForLyricsLookup() async {
        var waited = 0.0
        while !lyricsDone && !skipLyricsWait && waited < Self.lyricsWaitSeconds {
            await sleep(Self.lyricsStepSeconds)
            await Task.yield()
            waited += Self.lyricsStepSeconds
        }
    }

    /// The song's history with the take added. A song with no history yet gets its parts from the lyrics' sections
    /// when there are synced lyrics, else from fixed windows, and keeps them from then on. The parts `melody` covers
    /// are graded against it, with the take's readings shifted by `alignment`, and the rest against the take's own
    /// line on the mix. Without an alignment the take is graded as the song's clock placed it, and its summary has
    /// none.
    private func addToHistory(
        _ record: TakeRecord, to history: SongHistory?, melody: LearnedMelody?, alignment: Double?
    ) -> SongHistory {
        var updated: SongHistory
        if let history {
            updated = history
        } else {
            let windows = SongSections.lineWindows(lyricEntries, duration: record.track.duration)
            updated = SongHistory(
                track: record.track, source: windows.isEmpty ? .fixedWindows : .lyrics,
                sections: windows.isEmpty
                    ? SongSections.fixedWindows(duration: record.track.duration) : SongSections.sections(from: windows))
        }
        // A retry grades its own part only, even when its run-up fully covers a short neighbor.
        var graded = updated.sections
        if case .retry(let index) = record.kind { graded = graded.filter { $0.id == index } }
        let threshold = MelodyLine.threshold
        let results = graded.compactMap { section -> SectionResult? in
            let source: MelodySource
            let outcome: SectionOutcome
            if let melody, melody.covers(SongSpan(section.start, section.end)) {
                source = .learned
                outcome = TakeScorer.outcome(
                    section, record: record, melody: melody, alignment: alignment ?? 0, threshold: threshold)
            } else {
                source = .mix
                outcome = TakeScorer.outcome(section, record: record)
            }
            return outcome == .notSung ? nil : SectionResult(section: section.id, outcome: outcome, melody: source)
        }
        updated.takes.append(
            TakeSummary(
                id: record.id, date: record.date, kind: record.kind, songStart: record.songStart,
                songEnd: record.songEnd, results: results, alignment: melody == nil ? nil : alignment))
        return updated
    }

    /// Saves the take's readings, then the history that points to them, off the main actor. A failure is logged
    /// by its code, and the take still shows. A song whose history couldn't be opened is left unsaved.
    private func persist(_ history: SongHistory, tracks: TakeTracks, take: UUID) async {
        guard let store, !unavailableHistories.contains(history.track.storageID) else { return }
        // A regraded history that is still being written lands first, so the two writes never race.
        await regradeSave?.value
        await Task.detached(priority: .utility) {
            do {
                try store.saveTracks(tracks, take: take, track: history.track)
            } catch {
                store.note(.error, "a take's readings couldn't be saved: \(lyricsLogText(for: error))")
            }
            do {
                try store.save(history)
            } catch {
                store.note(.error, "a song history couldn't be saved: \(lyricsLogText(for: error))")
            }
        }.value
    }

    // MARK: Regrading

    /// What a regrade pass's detached work returns: the takes it graded again, and whether it went through every take.
    private struct RegradeOutcome: Sendable {
        var regraded: [TakeSummary]
        var finished: Bool
    }

    /// Asks for the song on screen's saved takes to be graded again against its melody where they were graded against
    /// the mix. Requests that arrive while a pass is running make it go around once more, so no second pass runs
    /// alongside it.
    private func requestRegrade() {
        regradeWanted = true
        guard regradeTask == nil else { return }
        regradeTask = Task { [weak self] in
            while let self, self.regradeWanted {
                self.regradeWanted = false
                await self.regradePass()
            }
            self?.regradeTask = nil
        }
    }

    /// Returns once no regrade is waiting or running.
    func waitForRegrade() async {
        await regradeTask?.value
    }

    /// One pass: the takes that still hold a result graded against the mix in a part the melody covers have their
    /// readings loaded off the main actor and are graded again. Each result is replaced in the history as it stands
    /// when the readings come back, so a take saved meanwhile is never lost, and the history is written once, at the
    /// end. A pass that is cut short changes nothing, and the next one finds the same work.
    private func regradePass() async {
        guard phase == .idle, let history, let melody, let track = melodyTrack,
            history.track.storageID == track.storageID
        else { return }
        let pending = Regrade.pending(history, melody: melody, skipping: regradeSkipped)
        guard !pending.isEmpty else { return }
        let takes = history.takes.filter { pending[$0.id] != nil }
        let sections = history.sections
        let threshold = MelodyLine.threshold
        let load = tracksLoader
        let recent = lastRecord.map { [$0.id: TakeTracks(singer: $0.singer, target: $0.target)] } ?? [:]
        regradeLoads += takes.count
        // A run that begins cancels this work, which then reads no more takes. The take it is reading finishes, and the
        // phase check below keeps its result out of the history while the run goes on.
        let work = Task.detached(priority: .utility) { () -> RegradeOutcome in
            var regraded: [TakeSummary] = []
            for take in takes {
                if Task.isCancelled { return RegradeOutcome(regraded: regraded, finished: false) }
                guard let ids = pending[take.id] else { continue }
                var found = recent[take.id]
                if found == nil { found = await load(take.id, track) }
                guard let tracks = found else { continue }
                regraded.append(
                    Regrade.regrade(
                        take, sections: sections, ids: ids, tracks: tracks, melody: melody, threshold: threshold))
            }
            return RegradeOutcome(regraded: regraded, finished: true)
        }
        regradeWork = work
        let outcome = await work.value
        regradeWork = nil

        // Whatever happened while the readings loaded, the results go into the history as it is now, when it is still
        // the song's and no run has begun.
        guard phase == .idle, var current = self.history, current.track.storageID == track.storageID else {
            if !outcome.finished { regradeWanted = true }
            return
        }
        let merged = Regrade.merge(outcome.regraded, into: current)
        current = merged.history
        let changed = merged.changed
        if outcome.finished {
            // What is still graded against the mix couldn't be regraded, and isn't tried again this session.
            for take in current.takes {
                for result in take.results where result.melody == .mix && pending[take.id]?.contains(result.section) == true {
                    regradeSkipped.insert(Regrade.Key(take: take.id, section: result.section))
                }
            }
        } else {
            regradeWanted = true
        }
        guard !changed.isEmpty else { return }
        publish(current)
        if let section = lastRetrySection, changed.contains(section), let earlier = lastComparison,
            let comparison = current.comparison(section: section), comparison.latestTake == earlier.latestTake
        {
            lastComparison = comparison
        }
        guard let store, !unavailableHistories.contains(current.track.storageID) else { return }
        let saved = current
        let write = Task.detached(priority: .utility) {
            do {
                try store.save(saved)
            } catch {
                store.note(.error, "a regraded song history couldn't be saved: \(lyricsLogText(for: error))")
            }
        }
        regradeSave = write
        await write.value
        regradeSave = nil
    }
}
