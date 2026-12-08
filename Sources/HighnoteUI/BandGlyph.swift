import HighnoteCore
import SwiftUI

/// A small Ink capsule holding the band, filled in Mint from the left up to a part's in-tune share. A part Highnote
/// couldn't hear is an empty capsule with a dashed outline. The row's text carries the number, so VoiceOver skips this.
struct BandGlyph: View {
    enum Kind {
        case graded(share: Double)
        case couldntHear
    }

    let kind: Kind

    static let size = CGSize(width: 44, height: 14)
    static let bandSize = CGSize(width: 36, height: 6)

    var body: some View {
        ZStack {
            Capsule().fill(Theme.ink)
            switch kind {
            case .graded(let share):
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.melody.opacity(Palette.pastBandOpacity))
                    Rectangle().fill(Theme.mint).frame(width: Self.bandSize.width * Self.clamped(share))
                }
                .frame(width: Self.bandSize.width, height: Self.bandSize.height)
                .clipShape(Capsule())
            case .couldntHear:
                Capsule()
                    .strokeBorder(Theme.melody.opacity(Palette.pastBandOpacity), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    .frame(width: Self.bandSize.width, height: Self.bandSize.height)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
    }

    /// A share that isn't a number draws as empty.
    private static func clamped(_ share: Double) -> Double {
        share.isFinite ? min(max(share, 0), 1) : 0
    }
}
