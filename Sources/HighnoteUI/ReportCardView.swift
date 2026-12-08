import HighnoteCore
import SwiftUI

/// How the song's parts stand, with the part to practice next first, and the chosen part on the right.
struct ReportCardView: View {
    let source: any ScreenSource
    let report: TakeReport
    @State private var selection: Int?
    @FocusState private var listFocused: Bool

    private static let listWidth: CGFloat = 300

    /// Weakest graded parts first, then the parts Highnote couldn't hear or found no melody for.
    private var practiced: [SectionRow] { rows.filter { $0.outcome != .notSung } }
    /// The parts not sung yet, in song order.
    private var unsung: [SectionRow] { rows.filter { $0.outcome == .notSung } }
    private var rows: [SectionRow] { TakeReport.practiceOrder(report.rows) }

    /// The parts whose grade is from the mix while the clean melody for them is on its way.
    private var checking: Set<Int> { source.partsCheckingCleanMelody(in: report) }

    /// The chosen part, else the one just retried, else the first in the list.
    private var selected: SectionRow? {
        rows.first { $0.id == selection } ?? rows.first { $0.id == source.lastRetrySection } ?? rows.first
    }

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: Self.listWidth)
            Rectangle().fill(Theme.divider).frame(width: 1)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var list: some View {
        List(selection: $selection) {
            // The summary and notes scroll with the rows, so a short window is never left with only a row or two. The
            // row can't be selected, so the arrow keys and the default selection only ever land on a part.
            summary
                .selectionDisabled()
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: Spacing.s, leading: 0, bottom: Spacing.xxs, trailing: 0))
            Section {
                ForEach(practiced) { row in partRow(row) }
            }
            if !unsung.isEmpty {
                Section {
                    ForEach(unsung) { row in partRow(row) }
                } header: {
                    Text(ReportCopy.notSungHeading).font(TypeScale.status).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .focused($listFocused)
        .background(Theme.surface)
        .onAppear {
            selection = selection ?? selected?.id
            listFocused = true
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(ReportCopy.summary(report)).font(TypeScale.summary).foregroundStyle(Theme.text)
            notes
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func partRow(_ row: SectionRow) -> some View {
        PartRow(
            row: row, label: PartLabel.text(for: row.section, entries: report.lyricEntries, source: report.source),
            start: report.source == .lyrics ? PartLabel.start(for: row.section) : nil, checking: checking.contains(row.id))
    }

    /// What the list says beside the summary: the song's learned state, the learner's progress, a take that wasn't
    /// saved, the fixed-window split, and where the run stopped.
    @ViewBuilder private var notes: some View {
        if source.learnedWholeSong == report.track.storageID { note(ReportCopy.allSet) }
        if let progress = source.learningProgress(for: report.track.storageID) { note(ReportCopy.learning(progress)) }
        if source.lastTakeNotSaved { note(ReportCopy.notSaved) }
        if report.source == .fixedWindows { note(ReportCopy.fixedWindowsNotice) }
        if let stoppedAt = report.stoppedEarlyAt { note(ReportCopy.stoppedNotice(at: stoppedAt)) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(TypeScale.status).foregroundStyle(Theme.secondaryText)
    }

    @ViewBuilder private var detail: some View {
        if let row = selected {
            let next = report.nextPart(after: row.id)
            PartDetail(source: source, report: report, row: row, next: next, select: { selection = $0 })
                .id(row.id)
                .focusedSceneValue(
                    \.partActions,
                    PartActions(
                        canPractice: KeyRule.canPractice(
                            phase: source.phase, canStart: source.pitchModelReady && !source.listensAtLaunch,
                            nowPlaying: source.nowPlaying, reportTrack: report.track),
                        practice: { source.retry(section: row.id) },
                        next: next.map { target in { selection = target } }))
        }
    }
}
