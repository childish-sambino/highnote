import HighnoteCore
import SwiftUI

/// A take on the dark stage: the lyric line above the lane, and the lane under it taking the rest of the height.
struct TakeStage: View {
    let source: any ScreenSource
    @AppStorage(LyricScale.key) private var lyricScale = 1.0

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if source.runHasLyrics {
                    LyricStrip(
                        source: source, size: LyricStrip.fontSize(stageHeight: geometry.size.height, scale: lyricScale))
                }
                LaneView(feed: source.lane)
            }
        }
    }
}

/// The lyric line being sung, large and centered, with the next one under it. It has one height for the whole take,
/// so the lane under it never moves, and it reads the song's lines itself, so a new line redraws this and not the
/// window.
struct LyricStrip: View {
    let source: any ScreenSource
    let size: CGFloat

    /// The current line's point size: a share of the stage's height, kept between 28 and 56 and scaled by the View
    /// menu's lyric size.
    static func fontSize(stageHeight: Double, scale: Double) -> CGFloat {
        CGFloat((min(max(stageHeight * 0.065, 28), 56) * scale).rounded())
    }

    private static let nextScale = 0.6
    private static let lineHeight = 1.25

    var body: some View {
        VStack(spacing: 0) {
            Text(source.currentLine ?? " ")
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.paper)
            Text(source.nextLine ?? " ")
                .font(.system(size: size * Self.nextScale, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.paper.opacity(Palette.secondaryOpacity))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .multilineTextAlignment(.center)
        .padding(.horizontal, Spacing.l)
        .frame(maxWidth: .infinity)
        .frame(height: size * Self.lineHeight * (1 + Self.nextScale) + 2 * Spacing.xs)
        .background(Theme.ink)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
