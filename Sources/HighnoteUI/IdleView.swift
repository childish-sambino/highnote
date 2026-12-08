import HighnoteCore
import SwiftUI

/// Nothing is running and there is no report: the song's learned melody when there is one, what to do, one large Start
/// Take, and one line about the song.
struct IdleView: View {
    let source: any ScreenSource

    private var canStart: Bool { source.pitchModelReady && !source.listensAtLaunch }

    var body: some View {
        let startEnabled = KeyRule.runButton(phase: source.phase, canStart: canStart)?.enabled ?? false
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: Spacing.m) {
                    if showsOverview {
                        MelodyOverviewView(source: source, thickness: 4)
                            .frame(height: proxy.size.height >= Self.tallIdleHeight ? 160 : 120)
                            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            // Ink is the desk's own ground in dark, so a hairline keeps the panel's edge there.
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Theme.paper.opacity(0.12), lineWidth: 1))
                    }
                    Text(ReportCopy.idleInstruction)
                        .font(TypeScale.title)
                        .foregroundStyle(Theme.text)
                    Button(ReportCopy.startTake) { source.startTake() }
                        .buttonStyle(PrimaryButtonStyle(size: .large))
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(!startEnabled)
                        .help(startHelp)
                    if startEnabled {
                        Text(ReportCopy.orPressSpace).font(TypeScale.body).foregroundStyle(Theme.secondaryText)
                    }
                    if let left = source.finishLearningLeft {
                        Button(ReportCopy.finishLearning(secondsLeft: left)) { source.finishLearning() }
                            .disabled(!KeyRule.canFinishLearning(phase: source.phase, canStart: canStart))
                    }
                    if let line = lastLine {
                        Text(line).font(TypeScale.body).foregroundStyle(Theme.secondaryText)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
                .padding(Spacing.l)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    /// The height of the area the idle screen is laid out in, which is the window's content less its header and status
    /// bar (88 points together), from which the overview is 160 points tall instead of 120.
    private static let tallIdleHeight: CGFloat = 720

    /// The song on screen has learned stretches to show.
    private var showsOverview: Bool {
        guard let melody = source.melody, !melody.learned.isEmpty, let song = source.nowPlaying else { return false }
        return source.melodyTrack?.storageID == song.storageID
    }

    private var startHelp: String {
        if source.listensAtLaunch { return ReportCopy.startTakeListening }
        return source.pitchModelReady ? "" : ReportCopy.startTakeNeedsModel
    }

    /// One line about the song: how far learning has got, else that it is learned, else the last take, else that the
    /// vocal model isn't downloaded yet.
    private var lastLine: String? {
        if let song = source.phase == .idle ? source.nowPlaying : source.runTrack,
            let progress = source.learningProgress(for: song.storageID) {
            return ReportCopy.learning(progress)
        }
        if source.learnedWholeSong != nil, source.learnedWholeSong == source.melodyTrack?.storageID {
            return ReportCopy.allSet
        }
        if let record = source.lastRecord {
            return ReportCopy.lastTake(title: record.track.title, start: record.songStart, end: record.songEnd)
        }
        if source.vocalModel == .missing { return ReportCopy.vocalModel(.missing) }
        return nil
    }
}
