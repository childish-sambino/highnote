import Foundation
import HighnoteCore

/// What the lane draws from: the recent pitch readings, the clocks that place them, and the learned melody ahead of
/// the playhead.
@MainActor public protocol LaneFeed: AnyObject {
    /// The host clock, in seconds.
    func now() -> Double
    /// The readings since `since`, with the host times the pitch history stores them under.
    func snapshot(since: Double) -> PitchSnapshot
    var inputLatency: Double { get }
    var outputLatency: Double { get }
    var upcoming: UpcomingLine? { get }
    var clock: SongClock? { get }
    var alignment: Double { get }
}

/// Everything the window shows and does, so the views never reach the live session and a fixture can stand in for it.
@MainActor public protocol ScreenSource: AnyObject {
    // The run
    var phase: TakePhase { get }
    var purpose: RunPurpose? { get }
    var problem: TakeProblem? { get }
    /// The running or last take's song.
    var runTrack: TrackInfo? { get }
    var heardSong: Double? { get }
    var currentLine: String? { get }
    var nextLine: String? { get }
    /// The running take's song has synced lyrics.
    var runHasLyrics: Bool { get }
    var listenProgress: ListenProgress? { get }
    var usesLiveLine: Bool { get }
    var lane: any LaneFeed { get }
    // The song on screen
    var nowPlaying: TrackInfo? { get }
    var musicAccess: MusicAccess? { get }
    var report: TakeReport? { get }
    /// What is saved about the report's song. Named apart from the session's pitch `history`.
    var songHistory: SongHistory? { get }
    var lastComparison: SectionComparison? { get }
    var lastRetrySection: Int? { get }
    var lastTakeNotSaved: Bool { get }
    var learnedWholeSong: String? { get }
    var finishLearningLeft: Double? { get }
    var melody: LearnedMelody? { get }
    var melodyTrack: TrackInfo? { get }
    var lastRecord: TakeRecord? { get }
    func partsCheckingCleanMelody(in report: TakeReport) -> Set<Int>
    func learningProgress(for storageID: String) -> LearningProgress?
    func tracks(for take: UUID) async -> TakeTracks?
    // The machine
    /// The pitch model is loaded.
    var pitchModelReady: Bool { get }
    /// The pitch model's status text when it is missing or failed, else nil.
    var pitchModelNotice: String? { get }
    var listening: Bool { get }
    var listensAtLaunch: Bool { get }
    /// The mic's status text when access is denied or the mic failed, else nil.
    var micNotice: String? { get }
    var outputDeviceName: String { get }
    var reportedOutputLatency: Double { get }
    var outputAdjustMilliseconds: Double { get set }
    var outputPlaysIntoTheRoom: Bool { get }
    var showsSilenceWarning: Bool { get }
    var targetError: String? { get }
    var vocalModel: VocalModelStatus { get }
    var showsTelemetry: Bool { get }
    /// The mic, Music, pitch model, vocal model, and timing status strings, joined with two spaces.
    var telemetryText: String { get }
    // Actions
    func startTake()
    func stopTake()
    func retry(section: Int)
    func finishLearning()
    func singNowInstead()
}
