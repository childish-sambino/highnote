import Foundation

/// A screen and the phase of the run under it, one side of a change.
public struct ScreenStage: Sendable, Equatable {
    public var kind: ScreenKind
    public var phase: TakePhase

    public init(kind: ScreenKind, phase: TakePhase) {
        self.kind = kind
        self.phase = phase
    }
}

/// A change of screen or phase, with what was running when it happened.
public struct ScreenChange: Sendable, Equatable {
    public var from: ScreenStage
    public var to: ScreenStage
    public var purpose: RunPurpose?
    /// The label of the part being practiced, when `purpose` is a practice take.
    public var practiceLabel: String?
    /// The problem that has stopped the run, when one has.
    public var problem: TakeProblem?

    public init(
        from: ScreenStage, to: ScreenStage, purpose: RunPurpose?, practiceLabel: String? = nil, problem: TakeProblem? = nil
    ) {
        self.from = from
        self.to = to
        self.purpose = purpose
        self.practiceLabel = practiceLabel
        self.problem = problem
    }
}

/// What VoiceOver is told, and when. It says that listening started and that it stopped, the result once, and a
/// problem once, in the words of the notice that shows it. A run that a problem ends is told by the problem alone,
/// not by "Stopped. Grading your take." as well, since nothing is graded.
public enum Announcements {
    /// What to say for a change, nil when it is nothing to say. Only a run starting to run and a run starting to finish
    /// are announced: the other changes are the screen getting ready, or the end of a run, which says what happened
    /// as a result or a problem. A run that finishes with a problem says nothing here.
    public static func text(for change: ScreenChange) -> String? {
        if change.to.phase == .running, change.from.phase != .running {
            switch (change.to.kind, change.purpose) {
            case (.learning, _): return ReportCopy.announceLearning
            case (.take, .take(.retry)?):
                return change.practiceLabel.map(ReportCopy.announcePracticing) ?? ReportCopy.announceListening
            case (.take, _): return ReportCopy.announceListening
            default: return nil
            }
        }
        if change.from.phase == .running, change.to.phase == .finishing, change.problem == nil {
            switch change.to.kind {
            case .learning: return ReportCopy.announceWrappingUp
            case .take: return ReportCopy.announceStopped
            default: return nil
            }
        }
        return nil
    }

    /// What to say when a problem appears: the notice's own sentence. The window says it once for each time the
    /// problem is set, whether the run never started or was stopped.
    public static func problem(_ problem: TakeProblem?) -> String? {
        problem.map(ReportCopy.message(for:))
    }

    /// A take's result, said once.
    public struct Result: Sendable, Equatable {
        /// The take it is of, which the window remembers so it isn't said again.
        public var take: UUID
        public var text: String
    }

    /// What to say now that a song's newest take may have a result. Nothing unless that take is the one this session
    /// just recorded (`recorded`), isn't the one already `spoken`, and the report is of its song, so opening a song's
    /// history says nothing. A full run says the report's summary. A practice says its banner, which compares it to
    /// the try before, and with no try before it says the part's own result, the words the detail leads with, so a
    /// practice is never followed by silence. A practice that stopped before its part ended says it isn't graded.
    public static func result(
        newest: UUID?, recorded: (take: UUID, song: String)?, spoken: UUID?, report: TakeReport?,
        comparison: SectionComparison?
    ) -> Result? {
        guard let newest, let recorded, newest == recorded.take, newest != spoken, let report,
            report.track.storageID == recorded.song
        else { return nil }
        switch report.latestKind {
        case .fullRun:
            return Result(take: newest, text: ReportCopy.summary(report))
        case .retry(let index):
            if let comparison, comparison.section == index, comparison.latestTake == newest,
                let banner = ReportCopy.banner(comparison)
            {
                return Result(take: newest, text: banner)
            }
            guard let row = report.rows.first(where: { $0.section.id == index }) else { return nil }
            // The report's row holds the part's newest outcome from any take, so a practice that stopped before its
            // part ended has none of its own and the row is still an earlier take's.
            let text = row.take == newest ? ReportCopy.partResult(row.outcome) : ReportCopy.retryNotGraded
            return Result(take: newest, text: text)
        }
    }

    /// The label of the part a practice take is of, when `purpose` is one and `report` has the part.
    public static func practiceLabel(for purpose: RunPurpose?, in report: TakeReport?) -> String? {
        guard case .take(.retry(let index))? = purpose, let report,
            let section = report.rows.first(where: { $0.section.id == index })?.section
        else { return nil }
        return PartLabel.text(for: section, entries: report.lyricEntries, source: report.source)
    }
}
