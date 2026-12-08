import HighnoteCore
import SwiftUI

/// Tells VoiceOver what the window does on its own: that listening started and stopped, each run's result once, and a
/// problem that stops a run. It has no size and draws nothing. It is a view of its own, so reading what it needs doesn't make the window's body
/// read it, and it reads nothing that changes with the song position.
struct Announcer: View {
    let source: any ScreenSource
    /// The take whose result was last spoken, so reopening a song's history never speaks an old one.
    @State private var spoken: UUID?

    private struct Stage: Equatable {
        var kind: ScreenKind
        var phase: TakePhase
    }

    var body: some View {
        let kind = ScreenKind.of(
            phase: source.phase, purpose: source.purpose, listening: source.listening, hasReport: source.report != nil)
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: Stage(kind: kind, phase: source.phase)) { old, new in
                let change = ScreenChange(
                    from: ScreenStage(kind: old.kind, phase: old.phase), to: ScreenStage(kind: new.kind, phase: new.phase),
                    purpose: source.purpose,
                    practiceLabel: Announcements.practiceLabel(for: source.purpose, in: source.report),
                    problem: source.problem)
                speak(Announcements.text(for: change))
            }
            .onChange(of: source.problem) { _, problem in
                speak(Announcements.problem(problem))
            }
            // The newest take of the song changes when a take is recorded and its report is published with it.
            .onChange(of: source.songHistory?.takes.last?.id) { _, newest in
                let recorded = source.lastRecord.map { (take: $0.id, song: $0.track.storageID) }
                guard
                    let result = Announcements.result(
                        newest: newest, recorded: recorded, spoken: spoken, report: source.report,
                        comparison: source.lastComparison)
                else { return }
                spoken = result.take
                speak(result.text)
            }
    }

    private func speak(_ text: String?) {
        guard let text else { return }
        AccessibilityNotification.Announcement(text).post()
    }
}
