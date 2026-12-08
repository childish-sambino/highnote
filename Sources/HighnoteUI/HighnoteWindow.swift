import AppKit
import HighnoteCore
import SwiftUI

/// The window: a header, the notices, the screen for what is happening, and the status bar. A run in progress is the
/// stage, always dark; the rest is the desk, which follows the system appearance.
///
/// This view reads only what picks the screen. The song position, the lyric lines, and every status string are read by
/// the views that draw them, so a tick re-renders those and not the window.
public struct HighnoteWindow: View {
    let source: any ScreenSource

    public init(source: any ScreenSource) {
        self.source = source
    }

    public var body: some View {
        let kind = ScreenKind.of(
            phase: source.phase, purpose: source.purpose, listening: source.listening, hasReport: source.report != nil)
        VStack(spacing: 0) {
            Header(source: source, kind: kind)
            NoticeList(source: source)
            // The screen is laid over a flexible space and clipped, so one taller than the window can't push the header
            // and the status bar out of it.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { main(kind) }
                .clipped()
            StatusBar(source: source, kind: kind)
        }
        .background(Theme.ground)
        .background(Announcer(source: source))
        .modifier(StageScheme(isStage: kind.isStage))
        .tint(Theme.action)
    }

    @ViewBuilder private func main(_ kind: ScreenKind) -> some View {
        switch kind {
        case .learning:
            LearningPanel(source: source)
        case .take:
            TakeStage(source: source)
        case .listeningAtLaunch:
            LaneView(feed: source.lane)
        case .report:
            if let report = source.report { ReportCardView(source: source, report: report) }
        case .idle:
            IdleView(source: source)
        }
    }
}

/// Makes the stage dark whatever the system appearance is: everything drawn inside, through the color scheme, and the
/// window's title bar, through its appearance. Off the stage nothing is overridden, so the desk follows the system,
/// including a change of system appearance made during a run.
private struct StageScheme: ViewModifier {
    let isStage: Bool

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.colorScheme) { scheme in
                if isStage { scheme = .dark }
            }
            .background(StageAppearance(isStage: isStage))
    }
}

/// Sets its window's appearance to dark aqua while `isStage`, and puts back what it was (normally nil, which follows
/// the system) when the stage ends or the view goes away.
///
/// The change is made in the update that asks for it whenever the view is already in a window, so the first frame of a
/// stage or of the desk after it draws with the right appearance. A view that isn't in a window yet makes it when it
/// moves into one.
private struct StageAppearance: NSViewRepresentable {
    let isStage: Bool

    @MainActor final class Coordinator {
        weak var window: NSWindow?
        var before: NSAppearance?
        var applied = false
        var isStage = false

        func update(window: NSWindow?, isStage: Bool) {
            self.isStage = isStage
            if isStage, !applied, let window {
                self.window = window
                before = window.appearance
                window.appearance = NSAppearance(named: .darkAqua)
                applied = true
            } else if !isStage, applied {
                restore()
            }
        }

        func restore() {
            guard applied else { return }
            window?.appearance = before
            applied = false
        }
    }

    /// Reports the window it lands in, so a stage that began before the view had one still goes dark.
    final class WindowView: NSView {
        var arrived: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { arrived?(window) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        let coordinator = context.coordinator
        view.arrived = { [weak coordinator] window in
            guard let coordinator else { return }
            coordinator.update(window: window, isStage: coordinator.isStage)
        }
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isStage = isStage
        if let window = view.window {
            coordinator.update(window: window, isStage: isStage)
        }
    }

    static func dismantleNSView(_ view: WindowView, coordinator: Coordinator) {
        coordinator.restore()
    }
}
