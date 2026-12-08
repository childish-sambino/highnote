import Foundation

/// One line under the header that says what is in the way or what to know. It carries a symbol and the sentence,
/// never a color.
public struct Notice: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable, Hashable {
        case problem, headphones, mic, silence, tapError, pitchModel, vocalModel, liveLine
    }

    public var kind: Kind
    public var text: String
    /// An SF Symbol name.
    public var symbol: String
    /// How far a download has got, 0...1, when the notice is about one.
    public var progress: Double?

    public var id: Kind { kind }

    public init(kind: Kind, text: String, symbol: String, progress: Double? = nil) {
        self.kind = kind
        self.text = text
        self.symbol = symbol
        self.progress = progress
    }
}

public enum Notices {
    /// The notices to show, in order: the take's problem, headphones, the mic, a silent tap, a tap error, the pitch
    /// model, the vocal model, and the live-line note. A sentence a problem already says isn't said again by the
    /// notice for the same cause.
    public static func list(
        problem: TakeProblem?, usesLiveLine: Bool, showsSilenceWarning: Bool, playsIntoTheRoom: Bool, outputName: String,
        tapError: String?, micNotice: String?, pitchModelNotice: String?, vocalModel: VocalModelStatus
    ) -> [Notice] {
        var notices: [Notice] = []
        if let problem {
            notices.append(Notice(kind: .problem, text: ReportCopy.message(for: problem), symbol: "exclamationmark.circle"))
        }
        if playsIntoTheRoom {
            notices.append(Notice(kind: .headphones, text: ReportCopy.speakers(outputName), symbol: "headphones"))
        }
        if let micNotice, !isMicUnavailable(problem) {
            notices.append(Notice(kind: .mic, text: micNotice, symbol: "mic.slash"))
        }
        if showsSilenceWarning, problem != .noMusicAudio {
            notices.append(Notice(kind: .silence, text: ReportCopy.silenceWarning, symbol: "speaker.slash"))
        }
        if let tapError {
            notices.append(Notice(kind: .tapError, text: tapError, symbol: "info.circle"))
        }
        if let pitchModelNotice, !isModelNotReady(problem) {
            notices.append(Notice(kind: .pitchModel, text: pitchModelNotice, symbol: "info.circle"))
        }
        switch vocalModel {
        case .downloading(let received):
            let share = Double(received) / Double(VocalModelPin.size)
            notices.append(
                Notice(
                    kind: .vocalModel, text: ReportCopy.vocalModel(vocalModel), symbol: "arrow.down.circle",
                    progress: min(max(share, 0), 1)))
        case .installing, .failed:
            notices.append(Notice(kind: .vocalModel, text: ReportCopy.vocalModel(vocalModel), symbol: "arrow.down.circle"))
        case .missing, .ready: break
        }
        if usesLiveLine, problem != .vocalModelNotReady {
            notices.append(
                Notice(kind: .liveLine, text: ReportCopy.message(for: .vocalModelNotReady), symbol: "info.circle"))
        }
        return notices
    }

    private static func isMicUnavailable(_ problem: TakeProblem?) -> Bool {
        if case .micUnavailable? = problem { true } else { false }
    }

    private static func isModelNotReady(_ problem: TakeProblem?) -> Bool {
        if case .modelNotReady? = problem { true } else { false }
    }
}
