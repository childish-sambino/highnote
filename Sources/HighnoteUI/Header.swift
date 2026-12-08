import HighnoteCore
import SwiftUI

/// The song, whether the mic is on, and the run button that Space presses.
struct Header: View {
    let source: any ScreenSource
    let kind: ScreenKind

    /// A take can start: the pitch model is loaded and Highnote isn't already listening since launch.
    private var canStart: Bool { source.pitchModelReady && !source.listensAtLaunch }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                chip
                songInfo
                Spacer(minLength: Spacing.m)
                controls
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs)
            .frame(minHeight: 52)
            .background(Theme.surface)
            Hairline()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The mic is on while a take runs or since launch, and off for a silent listen.
    @ViewBuilder private var chip: some View {
        switch kind {
        case .take where source.phase == .running, .listeningAtLaunch: ListeningChip()
        case .learning: MicOffChip()
        default: EmptyView()
        }
    }

    /// The part being practiced, while a practice take runs or finishes.
    private var practicedPart: SongSection? {
        guard case .take(.retry(let index))? = source.purpose, source.phase == .running || source.phase == .finishing,
            let report = source.report
        else { return nil }
        return report.rows.first { $0.section.id == index }?.section
    }

    private var songInfo: some View {
        let taking = source.phase == .running || source.phase == .finishing
        let song = taking ? source.runTrack : source.nowPlaying
        return VStack(alignment: .leading, spacing: 2) {
            if let song {
                Text(song.title).font(TypeScale.title).foregroundStyle(Theme.text).lineLimit(1)
                Text(subtitle(for: song)).font(TypeScale.body).foregroundStyle(Theme.secondaryText).lineLimit(1)
            } else {
                Text(ReportCopy.noSongText(source.musicAccess)).font(TypeScale.body).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    /// The artist, or what is being practiced.
    private func subtitle(for song: TrackInfo) -> String {
        guard let part = practicedPart, let report = source.report else { return song.artist }
        return ReportCopy.practicing(PartLabel.text(for: part, entries: report.lyricEntries, source: report.source))
    }

    @ViewBuilder private var controls: some View {
        if let rule = KeyRule.runButton(phase: source.phase, canStart: canStart) {
            switch rule.button {
            case .startTake:
                // The idle screen has its own, larger Start Take.
                if kind != .idle {
                    if let left = source.finishLearningLeft {
                        Button(ReportCopy.finishLearning(secondsLeft: left)) { source.finishLearning() }
                            .disabled(!KeyRule.canFinishLearning(phase: source.phase, canStart: canStart))
                    }
                    Button(ReportCopy.startTake) { source.startTake() }
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(!rule.enabled)
                        .help(startHelp)
                }
            case .stop:
                if case .take? = source.purpose { RunClock(source: source, practicing: practicedPart) }
                Button(ReportCopy.stop) { source.stopTake() }
                    .keyboardShortcut(.space, modifiers: [])
                    .help("Stop (Space)")
            }
        } else {
            switch source.phase {
            case .waitingForPermission: waiting(ReportCopy.waitingForPermission)
            case .preparing: waiting(ReportCopy.gettingMusicReady)
            default:
                if case .listen? = source.purpose {
                    waiting(ReportCopy.wrappingUp)
                } else {
                    waiting(ReportCopy.gradingYourTake)
                }
            }
        }
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: Spacing.xs) {
            ProgressView().controlSize(.small)
            Text(text).font(TypeScale.body).foregroundStyle(Theme.secondaryText)
        }
    }

    private var startHelp: String {
        if source.listensAtLaunch { return ReportCopy.startTakeListening }
        return source.pitchModelReady ? "" : ReportCopy.startTakeNeedsModel
    }
}

/// How far into the song, or the part, the take is, in its own view so the song position's ticks redraw this and not the header.
private struct RunClock: View {
    let source: any ScreenSource
    /// The part being practiced, whose clock counts in to it and then through it, in place of the whole song's.
    let practicing: SongSection?

    var body: some View {
        if let heard = source.heardSong, let duration = source.runTrack?.duration {
            Text(clock(heard: heard, total: duration))
                .font(TypeScale.body)
                .monospacedDigit()
                .foregroundStyle(Theme.text)
        }
    }

    private func clock(heard: Double, total: Double) -> String {
        guard let practicing else { return ReportCopy.runClock(heard: heard, total: total) }
        return ReportCopy.practiceClock(heard: heard, section: practicing)
    }
}

/// Highnote is listening: a Voice capsule.
struct ListeningChip: View {
    var body: some View {
        Label(ReportCopy.listeningChip, systemImage: "mic.fill")
            .font(TypeScale.body.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, Spacing.xs)
            .padding(.vertical, Spacing.xxs)
            .background(Theme.voice, in: Capsule())
    }
}

/// The microphone is off: an outlined capsule.
struct MicOffChip: View {
    var body: some View {
        Label(ReportCopy.micOffChip, systemImage: "mic.slash")
            .font(TypeScale.body)
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, Spacing.xs)
            .padding(.vertical, Spacing.xxs)
            // A one-point ring: a capsule of the text color with the header's surface inset in it.
            .background(Capsule().fill(Theme.surface).padding(1))
            .background(Capsule().fill(Theme.secondaryText))
    }
}
