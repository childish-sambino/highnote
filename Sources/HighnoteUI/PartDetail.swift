import HighnoteCore
import SwiftUI

/// One part: how the latest try went, what to do next, a plot of the try chosen, and every try of the part.
struct PartDetail: View {
    let source: any ScreenSource
    let report: TakeReport
    let row: SectionRow
    /// The part after this one in practice order.
    let next: Int?
    let select: (Int) -> Void
    @State private var chosen: UUID?
    @State private var plot: ReportPlot?
    @State private var plotStatus = SectionPlotView.Status.loading
    /// The plot's bottom edge, measured from the top of the scroll view's visible area.
    @State private var plotBottom: CGFloat = 0

    /// Text runs no wider than this, so a wide window doesn't stretch a sentence across it.
    private static let measure: CGFloat = 640
    /// The detail is wide enough for the tries and the lyrics to sit side by side.
    private static let sideBySideWidth: CGFloat = 852
    /// How far the plot's bottom edge may sit below the visible area before it counts as cut off.
    private static let cutOffSlack: CGFloat = 2

    /// The history is the one on screen, when it is this song's.
    private var attempts: [SectionAttempt] {
        guard let history = source.songHistory, history.track.storageID == report.track.storageID else { return [] }
        return history.attempts(section: row.id)
    }

    private var shown: UUID? { shownAttempt?.id }

    /// Everything the plot depends on, so it is built again when any of it changes: the try on screen, what it was graded
    /// against, how far its song time is from the melody's, and which line it is plotted against, which changes when the
    /// learned melody arrives or a regrade turns the try's grade from the mix's to the melody's.
    private struct PlotKey: Hashable {
        var take: UUID?
        var melody: MelodySource?
        var alignment: Double?
        var line: ReportPlot.Line?
    }

    private var plotKey: PlotKey {
        PlotKey(take: shown, melody: shownAttempt?.melody, alignment: shownAttempt?.take.alignment, line: plotLine)
    }

    private var plotLine: ReportPlot.Line? {
        shownAttempt.map {
            ReportPlot.line(
                graded: $0.melody, melodyLoaded: source.melodyTrack?.storageID == report.track.storageID,
                covers: coveredByMelody)
        }
    }

    private var shownAttempt: SectionAttempt? {
        attempts.first { $0.id == chosen } ?? attempts.first
    }

    private var comparison: SectionComparison? {
        source.lastComparison.flatMap { $0.section == row.id ? $0 : nil }
    }

    /// The last take retried this part and ended before it had a result for it.
    private var retryNotGraded: Bool {
        source.lastRetrySection == row.id && comparison == nil
    }

    private var onThisSong: Bool {
        source.nowPlaying?.storageID == report.track.storageID
    }

    private var canPractice: Bool {
        KeyRule.canPractice(
            phase: source.phase, canStart: source.pitchModelReady && !source.listensAtLaunch,
            nowPlaying: source.nowPlaying, reportTrack: report.track)
    }

    private var checking: Bool {
        source.partsCheckingCleanMelody(in: report).contains(row.id)
    }

    private var coveredByMelody: Bool {
        guard let melody = source.melody, source.melodyTrack?.storageID == report.track.storageID else { return false }
        return melody.covers(SongSpan(row.section.start, row.section.end))
    }

    private var lyricLines: [PartLabel.Line] {
        PartLabel.lines(for: row.section, entries: report.lyricEntries)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        heading
                        banner
                        result
                        actions
                    }
                    .frame(maxWidth: Self.measure, alignment: .leading)
                    if let attempt = shownAttempt {
                        plotBlock(attempt, height: min(max(0.42 * geometry.size.height, 150), 340))
                    }
                    notes.frame(maxWidth: Self.measure, alignment: .leading)
                    if !attempts.isEmpty { history }
                }
                .padding(Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .bottom) {
                if shownAttempt != nil, plotBottom > geometry.size.height + Self.cutOffSlack { plotContinues }
            }
        }
        .task(id: plotKey) { await loadPlot() }
    }

    // MARK: The result

    private var heading: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(PartLabel.text(for: row.section, entries: report.lyricEntries, source: report.source))
                .font(TypeScale.heading)
                .foregroundStyle(Theme.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            // A part named by its time range has said it already.
            if report.source == .lyrics {
                Text(PartLabel.range(for: row.section))
                    .font(TypeScale.body)
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    @ViewBuilder private var banner: some View {
        if let comparison, let text = ReportCopy.banner(comparison) {
            Text(text)
                .font(TypeScale.grade)
                .foregroundStyle(ReportCopy.improved(comparison) ? Theme.mintText : Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        if retryNotGraded {
            Text(ReportCopy.retryNotGraded)
                .font(TypeScale.grade)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The newest result for the part: the grade word and the in-tune share, how the tries went, what the mic heard,
    /// and which way the notes leaned. A part with no grade says why.
    @ViewBuilder private var result: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            switch row.outcome {
            case .graded(let grade):
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text(ReportCopy.levelWord(grade.level))
                        .foregroundStyle(grade.level == .spotOn ? Theme.mintText : Theme.text)
                    Text(ReportCopy.inTune(grade)).monospacedDigit().foregroundStyle(Theme.text)
                }
                .font(TypeScale.grade)
                if let trend = ReportCopy.trend(attempts) {
                    Text(trend).font(TypeScale.body).monospacedDigit().foregroundStyle(Theme.secondaryText)
                }
                HStack(spacing: Spacing.xxs) {
                    Image(systemName: "mic")
                    Text(ReportCopy.heard(grade.coverage)).monospacedDigit()
                }
                .font(TypeScale.body)
                .foregroundStyle(Theme.secondaryText)
                if let lean = ReportCopy.leanSentence(grade) {
                    Text(lean).font(TypeScale.body).foregroundStyle(Theme.text)
                }
            case .couldntHear, .noMelody, .notSung:
                Text(ReportCopy.text(for: row.outcome)).font(TypeScale.body).foregroundStyle(Theme.text)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                Button(comparison == nil ? ReportCopy.practiceThisPart : ReportCopy.tryItAgain) {
                    source.retry(section: row.id)
                }
                .buttonStyle(PrimaryButtonStyle(size: .large))
                .keyboardShortcut(.defaultAction)
                .disabled(!canPractice)
                if let next {
                    Button(ReportCopy.nextPart) { select(next) }.controlSize(.large)
                }
            }
            if !onThisSong {
                Text(ReportCopy.switchBack(to: report.track.title))
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.top, Spacing.xxs)
    }

    // MARK: The plot

    private func plotBlock(_ attempt: SectionAttempt, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            // The caption and the legend share a row when they fit, and stack when they don't.
            let caption = Text(ReportCopy.plotCaption(kind: attempt.take.kind, date: attempt.take.date))
                .font(TypeScale.body)
                .foregroundStyle(Theme.secondaryText)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                    caption.fixedSize()
                    Spacer(minLength: Spacing.s)
                    PlotLegend()
                }
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    caption.fixedSize(horizontal: false, vertical: true)
                    PlotLegend()
                }
            }
            SectionPlotView(
                plot: plot, status: plotStatus,
                labels: lyricLines.map { ($0.start, PartLabel.axisLabel($0.text)) }, outcome: attempt.outcome
            )
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { plotBottom = $0 }
        }
    }

    /// Says the plot runs on below the visible part of the detail, as it does in a short window.
    private var plotContinues: some View {
        HStack(spacing: Spacing.xxs) {
            Text(ReportCopy.plotContinuesBelow)
            Image(systemName: "chevron.down")
        }
        .font(TypeScale.status)
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xxs)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.divider, lineWidth: 1))
        .padding(.bottom, Spacing.s)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The song's learned melody over the part, when the part is covered by it and the try on screen was graded against
    /// it. A try graded against the mix is drawn against its own line, the one it was graded on.
    private func learnedLine(for attempt: SectionAttempt) -> [SongPoint]? {
        guard let melody = source.melody, coveredByMelody, attempt.melody == .learned else { return nil }
        return melody.points(from: row.section.start - 1, to: row.section.end + 1, threshold: MelodyLine.threshold)
    }

    /// Builds the plot when anything it depends on changes, and not on any other update. A try graded against the
    /// learned melody shows the loading state until the melody is there and the unavailable state when there is none for
    /// the part, and is never drawn against the take's own line. Otherwise the band is drawn alone while the try's line
    /// loads, and then the whole plot.
    private func loadPlot() async {
        plot = nil
        plotStatus = .loading
        guard let attempt = shownAttempt, let line = plotLine else { return }
        switch line {
        case .loading: return
        case .unavailable:
            plotStatus = .unavailable
            return
        case .own, .learned: break
        }
        let learned = line == .learned ? learnedLine(for: attempt) : nil
        if let learned {
            plot = ReportPlot.make(section: row.section, singer: [], target: learned, learned: nil, alignment: 0)
        }
        guard let tracks = await source.tracks(for: attempt.id), !Task.isCancelled else {
            if !Task.isCancelled { plotStatus = .unavailable }
            return
        }
        plot = ReportPlot.make(
            section: row.section, singer: tracks.singer, target: tracks.target, learned: learned,
            alignment: attempt.take.alignment ?? 0)
        plotStatus = .ready
    }

    // MARK: Notes

    private var showsGradedAgainstMix: Bool {
        row.outcome != .notSung && row.melody == .mix && !checking && coveredByMelody
    }

    private var showsGradedOnTheClock: Bool {
        guard let attempt = shownAttempt else { return false }
        return attempt.melody == .learned && attempt.take.alignment == nil
    }

    @ViewBuilder private var notes: some View {
        if checking || showsGradedAgainstMix || showsGradedOnTheClock {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if checking { note(ReportCopy.checkingCleanMelody) }
                if showsGradedAgainstMix { note(ReportCopy.gradedAgainstMix) }
                if showsGradedOnTheClock { note(ReportCopy.gradedOnTheClock) }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(TypeScale.body)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Tries and lyrics

    /// The tries table and the part's lyric lines, side by side when the detail is wide and stacked when it isn't.
    @ViewBuilder private var history: some View {
        if lyricLines.isEmpty {
            triesTable
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.xl) {
                    triesTable.frame(minWidth: 440, maxWidth: .infinity)
                    lyrics.frame(minWidth: 340, maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(minWidth: Self.sideBySideWidth)
                VStack(alignment: .leading, spacing: Spacing.l) {
                    triesTable
                    lyrics
                }
            }
        }
    }

    /// One row for each try, the number first. The height is the header and the rows, so the table has no blank row.
    private var triesTable: some View {
        Table(attempts, selection: Binding(get: { shown }, set: { chosen = $0 })) {
            TableColumn(ReportCopy.inTuneHeading) { Text(ReportCopy.tableInTune($0.outcome)).monospacedDigit() }
                .width(min: 110, ideal: 130)
            TableColumn(ReportCopy.heardYouHeading) { Text(ReportCopy.tableHeard($0.outcome)).monospacedDigit() }
                .width(min: 64, ideal: 76)
            TableColumn(ReportCopy.whenHeading) { Text(ReportCopy.takeTime($0.take.date)) }
                .width(min: 110, ideal: 170)
            TableColumn(ReportCopy.takeHeading) { Text(ReportCopy.takeKind($0.take.kind)) }
                .width(min: 64, ideal: 84)
        }
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .frame(height: Self.tableHeight(rows: attempts.count))
    }

    /// The table's header, `min(rows, 6)` rows, and a little room under them.
    static func tableHeight(rows: Int) -> CGFloat {
        28 + 24 * CGFloat(min(rows, 6)) + 4
    }

    private var lyrics: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            // Lines repeat in a chorus, so each is told apart by when it starts.
            ForEach(Array(lyricLines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text(SongTime.clock(line.start))
                        .font(TypeScale.status)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondaryText)
                    Text(line.text).font(TypeScale.body).foregroundStyle(Theme.text)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Which line is which on the plot: the song's band, the singer's line, and the stretches the singer was inside. Each
/// swatch sits on a small Ink panel, since the colors are made to be seen on Ink.
private struct PlotLegend: View {
    var body: some View {
        HStack(spacing: Spacing.s) {
            item(ReportCopy.legendSong, color: Theme.melody)
            item(ReportCopy.legendYou, color: Theme.voice)
            item(ReportCopy.legendInTune, color: Theme.mint)
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func item(_ text: String, color: Color) -> some View {
        HStack(spacing: Spacing.xs) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Theme.ink)
                .frame(width: 24, height: 10)
                .overlay(Capsule().fill(color).frame(width: 16, height: 6))
            Text(text).font(TypeScale.axis).foregroundStyle(Theme.secondaryText)
        }
    }
}
