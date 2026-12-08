import Foundation
import HighnoteCore
import HighnoteUI

/// The window reads the session through these two protocols, so the views never name `SingSession`.
extension SingSession: ScreenSource, LaneFeed {
    // The run
    var phase: TakePhase { takes.phase }
    var purpose: RunPurpose? { takes.purpose }
    var problem: TakeProblem? { takes.problem }
    var runTrack: TrackInfo? { takes.track }
    var heardSong: Double? { takes.heardSong }
    var currentLine: String? { takes.currentLine }
    var nextLine: String? { takes.nextLine }
    var runHasLyrics: Bool { !takes.lyricEntries.isEmpty }
    var listenProgress: ListenProgress? { takes.listenProgress }
    var usesLiveLine: Bool { takes.usesLiveLine }
    var lane: any LaneFeed { self }

    // The song on screen
    var nowPlaying: TrackInfo? { takes.nowPlaying }
    var musicAccess: MusicAccess? { takes.access }
    var report: TakeReport? { takes.report }
    var songHistory: SongHistory? { takes.history }
    var lastComparison: SectionComparison? { takes.lastComparison }
    var lastRetrySection: Int? { takes.lastRetrySection }
    var lastTakeNotSaved: Bool { takes.lastTakeNotSaved }
    var learnedWholeSong: String? { takes.learnedWholeSong }
    var finishLearningLeft: Double? { takes.finishLearningLeft }
    var melody: LearnedMelody? { takes.melody }
    var melodyTrack: TrackInfo? { takes.melodyTrack }
    var lastRecord: TakeRecord? { takes.lastRecord }

    func partsCheckingCleanMelody(in report: TakeReport) -> Set<Int> {
        takes.partsCheckingCleanMelody(in: report)
    }

    func learningProgress(for storageID: String) -> LearningProgress? {
        learner.progress(for: storageID)
    }

    func tracks(for take: UUID) async -> TakeTracks? {
        await takes.tracks(for: take)
    }

    // The machine
    var pitchModelReady: Bool { modelStatus == .ready }

    var pitchModelNotice: String? {
        switch modelStatus {
        case .missing, .failed: modelStatus.text
        case .loading, .ready: nil
        }
    }

    /// The mic's status text when access is denied or the mic failed. `micStatus` is read first, whatever the state is,
    /// since it is what the window observes: `mic.state` isn't observed.
    var micNotice: String? {
        let status = micStatus
        switch mic.state {
        case .denied, .failed: return status
        case .off, .running: return nil
        }
    }

    var vocalModel: VocalModelStatus { learner.modelStatus }

    /// `-showTelemetry YES` or the `showTelemetry` default, read once per launch. `bool(forKey:)` also reads a
    /// launch argument.
    var showsTelemetry: Bool { Self.telemetryRequested }

    var telemetryText: String {
        ([micStatus, musicStatus, modelStatus.text, ReportCopy.vocalModel(learner.modelStatus)] + timingItems)
            .joined(separator: "  ")
    }

    // The lane
    func now() -> Double { HostClock.now() }
    var upcoming: UpcomingLine? { takes.upcoming }
    var clock: SongClock? { takes.clock }
    var alignment: Double { takes.alignment }

    private static let telemetryRequested = UserDefaults.standard.bool(forKey: "showTelemetry")

    private var timingItems: [String] {
        var items: [String] = []
        if let milliseconds = targetStats.inferenceMilliseconds { items.append("Update \(Int(milliseconds.rounded())) ms") }
        if let trail = targetTrailMilliseconds { items.append("Target trails now by \(Int(trail.rounded())) ms") }
        return items
    }
}
