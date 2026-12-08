import Foundation
import HighnoteCore
import HighnoteUI
import Observation

/// A `ScreenSource` of made-up state: every member is a stored value with an idle default, and the actions only
/// note what was asked.
@MainActor
@Observable
final class FixtureScreen: ScreenSource {
    // The run
    var phase = TakePhase.idle
    var purpose: RunPurpose?
    var problem: TakeProblem?
    var runTrack: TrackInfo?
    var heardSong: Double?
    var currentLine: String?
    var nextLine: String?
    var runHasLyrics = false
    var listenProgress: ListenProgress?
    var usesLiveLine = false
    var lane: any LaneFeed = FixtureLane()
    // The song on screen
    var nowPlaying: TrackInfo?
    var musicAccess: MusicAccess? = .allowed
    var report: TakeReport?
    var songHistory: SongHistory?
    var lastComparison: SectionComparison?
    var lastRetrySection: Int?
    var lastTakeNotSaved = false
    var learnedWholeSong: String?
    var finishLearningLeft: Double?
    var melody: LearnedMelody?
    var melodyTrack: TrackInfo?
    var lastRecord: TakeRecord?
    var checkingParts: Set<Int> = []
    var learning: [String: LearningProgress] = [:]
    var takeTracks: [UUID: TakeTracks] = [:]
    // The machine
    var pitchModelReady = true
    var pitchModelNotice: String?
    var listening = false
    var listensAtLaunch = false
    var micNotice: String?
    var outputDeviceName = "Placeholder Headphones"
    var reportedOutputLatency = 0.16
    var outputAdjustMilliseconds = 0.0
    var outputPlaysIntoTheRoom = false
    var showsSilenceWarning = false
    var targetError: String?
    var vocalModel = VocalModelStatus.ready
    var showsTelemetry = false
    /// What the actions were asked to do, in order, for example "startTake" or "retry 3".
    var actions: [String] = []

    var telemetryText = "Microphone off  Music is paused  Model ready  Vocal model ready"

    func partsCheckingCleanMelody(in report: TakeReport) -> Set<Int> { checkingParts }
    func learningProgress(for storageID: String) -> LearningProgress? { learning[storageID] }
    func tracks(for take: UUID) async -> TakeTracks? { takeTracks[take] }

    func startTake() { actions.append("startTake") }
    func stopTake() { actions.append("stopTake") }
    func retry(section: Int) { actions.append("retry \(section)") }
    func finishLearning() { actions.append("finishLearning") }
    func singNowInstead() { actions.append("singNowInstead") }
}
