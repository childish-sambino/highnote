import HighnoteCore
import SwiftUI

/// Shown while a silent listen runs, on the dark stage: Highnote plays the song with Music muted and learns its
/// melody, with the microphone off. The melody's line fills in where it has learned, a quiet band marks what the
/// listen has heard and not learned yet, and the time left is the one number.
struct LearningPanel: View {
    let source: any ScreenSource

    /// The listen is for only the parts of the song that aren't learned yet.
    private var finishingSong: Bool {
        guard let duration = source.melodyTrack?.duration, let purpose = source.purpose else { return false }
        return purpose.isFinishingListen(duration: duration)
    }

    /// Nothing is learned yet in a whole-song listen, so the strip has no melody line for the first minute or so.
    private var explainsFirstBatch: Bool {
        MelodyOverview.explainsFirstBatch(
            purpose: source.purpose, duration: source.melodyTrack?.duration, learned: source.melody?.learned)
    }

    /// The overview is this share of the panel's height, between these.
    private static let overviewShare: CGFloat = 0.3
    private static let overviewHeights: ClosedRange<CGFloat> = 120...260

    var body: some View {
        GeometryReader { proxy in
            column(overviewHeight: min(max(proxy.size.height * Self.overviewShare, Self.overviewHeights.lowerBound), Self.overviewHeights.upperBound))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Theme.ink)
    }

    /// The panel's content, which is pinned to the panel's top and leading edges.
    private func column(overviewHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(finishingSong ? ReportCopy.finishingTitle : ReportCopy.learningTitle)
                .font(TypeScale.heading)
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            Text(finishingSong ? ReportCopy.finishingBody : ReportCopy.learningBody)
                .font(TypeScale.body)
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: 640, alignment: .leading)
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                MelodyOverviewView(source: source, thickness: 6, showsPosition: true)
                    .frame(height: overviewHeight)
                    // Real text, which VoiceOver reads although the strip's canvas is hidden from it.
                    .overlay(alignment: .topLeading) {
                        if explainsFirstBatch {
                            // Ink behind the words keeps the position marker from running through them.
                            Text(ReportCopy.firstBatchCaption)
                                .font(TypeScale.status)
                                .foregroundStyle(Theme.secondaryText)
                                .padding(.horizontal, Spacing.xxs)
                                .background(Theme.ink)
                                .padding(Spacing.xs)
                        }
                    }
                // The strip's two ends. The time left carries the information, so VoiceOver skips these.
                if let duration = source.overviewDuration {
                    HStack {
                        Text(ReportCopy.stripStart)
                        Spacer()
                        Text(ReportCopy.stripEnd(duration: duration))
                    }
                    .font(TypeScale.axis)
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityHidden(true)
                }
            }
            // The header says it while the listen wraps up, so the panel's own line is hidden then. It keeps its
            // space, so nothing above it moves when the listen starts or stops. It sits under the strip's trailing end,
            // beside the stretch that is left.
            ListenStateLine(source: source)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .shown(source.phase != .finishing)
            // Sing Now Instead only while a whole-song listen runs: it is the one thing a person can still ask of it.
            // A whole-song listen keeps the row's space while it prepares and wraps up.
            if !finishingSong {
                let offered = KeyRule.canSingNowInstead(
                    phase: source.phase, purpose: source.purpose, duration: source.melodyTrack?.duration)
                HStack(spacing: Spacing.s) {
                    Button(ReportCopy.singNowInstead) { source.singNowInstead() }
                        .disabled(!offered)
                    Text(ReportCopy.singNowInsteadNote)
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 640, alignment: .leading)
                }
                .shown(offered)
            }
            Text(ReportCopy.muteHint)
                .font(TypeScale.body)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.top, Spacing.xl)
        .padding([.leading, .trailing, .bottom], Spacing.l)
    }
}

private extension View {
    /// Draws the view, or keeps only its space: unseen, untouchable, and unread by VoiceOver.
    func shown(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
    }
}

/// The time the listen has left, or "Starting…" before its first tick. It reads the listen's progress itself, so a tick
/// redraws this line and not the panel.
private struct ListenStateLine: View {
    let source: any ScreenSource

    var body: some View {
        Text(ReportCopy.listenCount(source.listenProgress))
            .font(TypeScale.title)
            .monospacedDigit()
            .foregroundStyle(Theme.text)
    }
}
