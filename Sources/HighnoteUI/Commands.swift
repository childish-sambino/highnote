import HighnoteCore
import SwiftUI

/// What the report card's selected part can do, for the Take menu.
struct PartActions {
    var canPractice: Bool
    var practice: () -> Void
    /// Moves to the part after the selected one, or nil when there is none.
    var next: (() -> Void)?
}

private struct PartActionsKey: FocusedValueKey {
    typealias Value = PartActions
}

extension FocusedValues {
    var partActions: PartActions? {
        get { self[PartActionsKey.self] }
        set { self[PartActionsKey.self] = newValue }
    }
}

/// The lyric size steps, shared by the View menu and the lyrics.
enum LyricScale {
    static let key = "lyricScale"
    static let steps = [0.8, 0.9, 1.0, 1.15, 1.3, 1.5]

    static func bigger(than scale: Double) -> Double {
        steps.first { $0 > scale + 0.001 } ?? steps[steps.count - 1]
    }

    static func smaller(than scale: Double) -> Double {
        steps.last { $0 < scale - 0.001 } ?? steps[0]
    }
}

/// The Take and View menus. Space and Return stay on the buttons in the window, since a plain key on a menu item
/// would match whatever has focus.
public struct HighnoteCommands: Commands {
    let source: any ScreenSource
    @FocusedValue(\.partActions) private var partActions
    @AppStorage(LyricScale.key) private var lyricScale = 1.0

    public init(source: any ScreenSource) {
        self.source = source
    }

    private var canStart: Bool { source.pitchModelReady && !source.listensAtLaunch }

    private var canStartTake: Bool {
        let rule = KeyRule.runButton(phase: source.phase, canStart: canStart)
        return rule?.button == .startTake && rule?.enabled == true
    }

    public var body: some Commands {
        CommandMenu("Take") {
            Button(ReportCopy.startTake) { source.startTake() }
                .disabled(!canStartTake)
            Button(ReportCopy.stop) { source.stopTake() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(source.phase != .running)
            Divider()
            Button(ReportCopy.practiceThisPart) { partActions?.practice() }
                .disabled(partActions?.canPractice != true)
            Button(ReportCopy.nextPart) { partActions?.next?() }
                .disabled(partActions?.next == nil)
            Divider()
            Button(ReportCopy.singNowInstead) { source.singNowInstead() }
                .disabled(!singsNowInstead)
            Button(ReportCopy.finishLearningItem) { source.finishLearning() }
                .disabled(
                    source.finishLearningLeft == nil
                        || !KeyRule.canFinishLearning(phase: source.phase, canStart: canStart))
        }
        CommandGroup(after: .toolbar) {
            Button(ReportCopy.biggerLyrics) { lyricScale = LyricScale.bigger(than: lyricScale) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(lyricScale >= LyricScale.steps[LyricScale.steps.count - 1])
            Button(ReportCopy.smallerLyrics) { lyricScale = LyricScale.smaller(than: lyricScale) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(lyricScale <= LyricScale.steps[0])
            Button(ReportCopy.defaultLyricSize) { lyricScale = 1.0 }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(lyricScale == 1.0)
        }
    }

    /// A whole-song listen is running, so a take can take over.
    private var singsNowInstead: Bool {
        KeyRule.canSingNowInstead(phase: source.phase, purpose: source.purpose, duration: source.melodyTrack?.duration)
    }
}
