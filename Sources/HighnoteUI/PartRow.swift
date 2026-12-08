import HighnoteCore
import SwiftUI

/// One part in the report's list. A part that was graded leads with its band glyph, its label and start, the in-tune
/// share as the biggest thing in the row, and under it, quieter, how much of the part the mic heard. A part with no
/// grade says why, and a part not sung is its label and start.
struct PartRow: View {
    let row: SectionRow
    let label: String
    /// When the part starts, which tells apart parts whose first words match. Nil when the label is the time range.
    let start: String?
    /// The grade is from the mix, and the clean melody for this part is on its way.
    let checking: Bool
    /// A selected row is drawn on the accent color, where the desk's own text colors don't read.
    @Environment(\.backgroundProminence) private var prominence

    private var selected: Bool { prominence == .increased }
    private var primary: AnyShapeStyle { selected ? AnyShapeStyle(Color(Palette.white)) : AnyShapeStyle(Theme.text) }
    private var secondary: AnyShapeStyle {
        selected ? AnyShapeStyle(Color(Palette.white).opacity(0.85)) : AnyShapeStyle(Theme.secondaryText)
    }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            glyph
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    Text(label)
                        .font(TypeScale.body)
                        .foregroundStyle(primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let start {
                        Text(start).font(TypeScale.status).monospacedDigit().foregroundStyle(secondary)
                    }
                }
                detail
            }
        }
        .padding(.vertical, Spacing.xxs)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var glyph: some View {
        switch row.outcome {
        case .graded(let grade): BandGlyph(kind: .graded(share: grade.inTune)).padding(.top, 2)
        case .couldntHear: BandGlyph(kind: .couldntHear).padding(.top, 2)
        case .noMelody, .notSung: EmptyView()
        }
    }

    @ViewBuilder private var detail: some View {
        switch row.outcome {
        case .graded(let grade):
            Text(ReportCopy.inTune(grade)).font(TypeScale.title).monospacedDigit().foregroundStyle(primary)
            HStack(spacing: Spacing.xxs) {
                Image(systemName: "mic").font(.system(size: 11))
                Text(ReportCopy.rowHeard(grade)).monospacedDigit()
            }
            .font(TypeScale.status)
            .foregroundStyle(secondary)
        case .couldntHear, .noMelody:
            if let text = ReportCopy.rowNumber(row.outcome) {
                Text(text).font(TypeScale.status).foregroundStyle(secondary)
            }
        case .notSung:
            EmptyView()
        }
        if checking {
            Text(ReportCopy.checkingCleanMelody).font(TypeScale.status).foregroundStyle(secondary)
        }
    }
}
