import Foundation

/// The run button the window shows, which Space presses.
public enum RunButton: Sendable, Equatable {
    case startTake, stop
}

/// When the keyboard shortcuts have a button to press.
public enum KeyRule {
    /// The one run button for `phase`, and whether it can be pressed. While Music is being readied, while waiting
    /// for permission, and while a run finishes there is none, so Space has nothing to press.
    public static func runButton(phase: TakePhase, canStart: Bool) -> (button: RunButton, enabled: Bool)? {
        switch phase {
        case .idle: (.startTake, canStart)
        case .running: (.stop, true)
        case .waitingForPermission, .preparing, .finishing: nil
        }
    }

    /// Whether Finish Learning can be pressed: the window is idle, since the idle screen also shows while Music is
    /// being readied, and a take can start.
    public static func canFinishLearning(phase: TakePhase, canStart: Bool) -> Bool {
        phase == .idle && canStart
    }

    /// Whether Sing Now Instead is offered: a listen of the whole song is running. A listen that only finishes a
    /// song's unlearned parts, one that is wrapping up, and one that is still being readied have none. `duration` is
    /// the song's length, nil when it isn't known.
    public static func canSingNowInstead(phase: TakePhase, purpose: RunPurpose?, duration: Double?) -> Bool {
        guard phase == .running, case .listen? = purpose else { return false }
        return duration.map { purpose?.isFinishingListen(duration: $0) != true } ?? true
    }

    /// Whether a part of the report can be practiced: the window is idle, a take can start, and Music is on the
    /// report's song.
    public static func canPractice(phase: TakePhase, canStart: Bool, nowPlaying: TrackInfo?, reportTrack: TrackInfo) -> Bool {
        phase == .idle && canStart && nowPlaying?.storageID == reportTrack.storageID
    }
}
