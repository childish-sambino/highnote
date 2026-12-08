import Foundation

/// Which of the window's screens shows. A run in progress is the stage, always dark; the rest is the desk, which
/// follows the system appearance.
public enum ScreenKind: Sendable, Equatable {
    case idle, report, learning, take, listeningAtLaunch

    public var isStage: Bool {
        switch self {
        case .learning, .take, .listeningAtLaunch: true
        case .idle, .report: false
        }
    }

    /// A listen shows the learning panel from the moment it starts, a take shows the lane while it runs and while
    /// it finishes, and a take still waiting for Music or for permission is on the desk.
    public static func of(phase: TakePhase, purpose: RunPurpose?, listening: Bool, hasReport: Bool) -> ScreenKind {
        if phase != .idle, case .listen? = purpose { return .learning }
        if phase == .running || phase == .finishing, case .take? = purpose { return .take }
        if phase == .idle, listening { return .listeningAtLaunch }
        return hasReport ? .report : .idle
    }
}
