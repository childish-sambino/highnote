import HighnoteCore
import SwiftUI

/// A song's learned melody across its whole length, as one flowing line of a constant thickness in Melody on Ink that
/// follows its shape. It draws only what is learned: where a stretch isn't, there is a faint line at mid-height and no
/// line, and with nothing learned yet there is only the faint line. The learning panel adds a marker at the song
/// position being heard, and a quiet band with a drifting dashed line over what this listen has heard and not learned
/// yet.
struct MelodyOverviewView: View {
    let source: any ScreenSource
    /// The line's thickness in points.
    var thickness: CGFloat = 6
    /// Draw the song position and the heard-but-not-learned band, as the learning panel does.
    var showsPosition = false
    @State private var memo = OverviewMemo()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            // A first listen has no melody until its first minute has been processed, and the overview is drawn from the
            // song's length until then.
            if let duration = source.overviewDuration {
                let layout = memo.layout(
                    melody: source.melody, duration: duration, songID: source.overviewSong?.storageID ?? "", size: geometry.size,
                    thickness: thickness)
                // The listen's last position stands in for the one its run no longer reports while it wraps up.
                let heard = showsPosition ? heardPosition(songID: source.overviewSong?.storageID ?? "") : nil
                let working =
                    showsPosition
                    ? MelodyOverview.working(
                        purpose: source.purpose, heard: heard, learned: source.melody?.learned ?? [])
                    : []
                // The timeline only moves the dashes. The layout above is not rebuilt for its ticks.
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: working.isEmpty || reduceMotion)) { timeline in
                    let phase =
                        reduceMotion
                        ? 0
                        : MelodyOverview.dashPhase(
                            seconds: timeline.date.timeIntervalSinceReferenceDate, speed: OverviewPainter.workingSpeed,
                            period: OverviewPainter.workingDashPeriod)
                    Canvas { context, size in
                        OverviewPainter.draw(
                            &context, size: size, layout: layout, heard: heard, working: working, dashPhase: phase,
                            thickness: thickness)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func heardPosition(songID: String) -> Double? {
        let position = MelodyOverview.heardPosition(
            live: source.heardSong, remembered: memo.listenPosition, songID: songID, purpose: source.purpose,
            phase: source.phase)
        memo.listenPosition = position.remembered
        return position.heard
    }
}

extension ScreenSource {
    /// The song the overview is of.
    var overviewSong: TrackInfo? { melodyTrack ?? runTrack ?? nowPlaying }

    /// How long that song is, from its melody once there is one.
    var overviewDuration: Double? { melody?.duration ?? overviewSong?.duration }
}

/// What the overview draws, worked out for a song's learned stretches at a size: the line, the faint lines over what is
/// left to learn, and the song's length.
public struct OverviewLayout {
    var duration: Double
    var line: Path
    var gaps: Path
}

/// Holds the overview's layout between frames. It is a plain class that the view mutates while drawing and never
/// observes. The layout is built again when the learned stretches, the song, the song's length, the size, or the
/// thickness change, and not for the song position's ticks. The pitch range is kept from one build to the next for a
/// song, and only ever grows, so the line doesn't rescale as more is learned.
@MainActor
public final class OverviewMemo {
    /// How wide a column is, about, in points.
    static let columnPoints = 2.0

    private struct Key: Equatable {
        var learned: [SongSpan]
        var duration: Double
        var songID: String
        var size: CGSize
        var thickness: CGFloat
    }

    private var key: Key?
    private var layout: OverviewLayout?
    private var range: PitchRange?
    /// How many times the layout has been built.
    public private(set) var builds = 0
    /// The last song position the listen on screen was heard at, for `MelodyOverview.heardPosition`. It is not part of
    /// the layout, so it never rebuilds it.
    var listenPosition: ListenPosition?

    public init() {}

    /// The layout for `melody`, nil while nothing has been learned yet.
    public func layout(
        melody: LearnedMelody?, duration: Double, songID: String, size: CGSize, thickness: CGFloat
    ) -> OverviewLayout {
        let wanted = Key(
            learned: melody?.learned ?? [], duration: duration, songID: songID, size: size, thickness: thickness)
        if let layout, key == wanted { return layout }
        if key?.songID != songID { range = nil }
        let built = build(melody, wanted)
        key = wanted
        layout = built
        builds += 1
        return built
    }

    private func build(_ melody: LearnedMelody?, _ key: Key) -> OverviewLayout {
        var line = Path()
        var gaps = Path()
        let size = key.size
        guard size.width >= 1, size.height >= 1, key.duration.isFinite, key.duration > 0 else {
            return OverviewLayout(duration: 0, line: line, gaps: gaps)
        }
        let width = Double(size.width)
        let height = Double(size.height)
        if let melody, !melody.learned.isEmpty {
            let columns = MelodyOverview.columns(
                melody, count: max(1, Int(width / Self.columnPoints)), threshold: MelodyLine.threshold)
            range = MelodyOverview.range(of: columns, keeping: range)
            if let range {
                let columnWidth = width / Double(columns.count)
                // The line keeps its thickness inside the panel, so it is drawn between half a thickness from each edge.
                let inset = Double(key.thickness) / 2
                // A column past the range, which is fitted to all but the highest and lowest 5%, is drawn at its edge.
                func y(_ midi: Double) -> Double {
                    inset + (1 - min(max((midi - range.low) / range.span, 0), 1)) * (height - 2 * inset)
                }
                for run in MelodyOverview.runs(columns) {
                    for column in run {
                        guard let midi = columns[column] else { continue }
                        let point = CGPoint(x: (Double(column) + 0.5) * columnWidth, y: y(midi))
                        if column == run.lowerBound {
                            line.move(to: point)
                            // A run of one column is a dot, since a round cap puts one on a line of no length.
                            if run.count == 1 { line.addLine(to: CGPoint(x: point.x + 0.01, y: point.y)) }
                        } else {
                            line.addLine(to: point)
                        }
                    }
                }
            }
        }
        for gap in MelodyOverview.unlearned(duration: key.duration, learned: key.learned) {
            gaps.move(to: CGPoint(x: gap.start / key.duration * width, y: height / 2))
            gaps.addLine(to: CGPoint(x: gap.end / key.duration * width, y: height / 2))
        }
        return OverviewLayout(duration: key.duration, line: line, gaps: gaps)
    }
}

enum OverviewPainter {
    /// The faint line over what isn't learned.
    static let gapOpacity = 0.2
    /// The band over what this listen has heard and not learned yet.
    static let workingFillOpacity = 0.08
    static let workingLineOpacity = 0.45
    static let workingLineWidth: CGFloat = 2
    /// Dash and gap lengths of the line through the band.
    static let workingDash: [CGFloat] = [3, 5]
    static let workingDashPeriod = Double(workingDash.reduce(0, +))
    /// How fast the dashes drift toward the marker, in points a second.
    static let workingSpeed = 8.0

    static func draw(
        _ context: inout GraphicsContext, size: CGSize, layout: OverviewLayout, heard: Double?, working: [SongSpan],
        dashPhase: Double, thickness: CGFloat
    ) {
        guard layout.duration > 0 else { return }
        let bands = working.map { span in
            CGRect(
                x: span.start / layout.duration * size.width, y: 0, width: span.length / layout.duration * size.width,
                height: size.height)
        }
        // The band's dashed line stands in for the faint line, so the faint line is clipped out of the bands.
        context.drawLayer { layer in
            var outside = Path(CGRect(origin: .zero, size: size))
            for band in bands { outside.addRect(band) }
            layer.clip(to: outside, style: FillStyle(eoFill: true))
            layer.stroke(layout.gaps, with: .color(Theme.paper.opacity(gapOpacity)), lineWidth: 1)
        }
        for band in bands {
            context.fill(Path(band), with: .color(Theme.melody.opacity(workingFillOpacity)))
            context.drawLayer { layer in
                layer.clip(to: Path(band))
                var line = Path()
                line.move(to: CGPoint(x: band.minX, y: size.height / 2))
                line.addLine(to: CGPoint(x: band.maxX, y: size.height / 2))
                layer.stroke(
                    line, with: .color(Theme.melody.opacity(workingLineOpacity)),
                    style: StrokeStyle(
                        lineWidth: workingLineWidth, lineCap: .butt, dash: workingDash, dashPhase: dashPhase))
            }
        }
        context.stroke(
            layout.line, with: .color(Theme.melody),
            style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round))
        if let heard, heard >= 0, heard <= layout.duration {
            let x = CGFloat(heard / layout.duration) * size.width
            var marker = Path()
            marker.move(to: CGPoint(x: x, y: 0))
            marker.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(marker, with: .color(Theme.paper.opacity(Palette.playheadOpacity)), lineWidth: LanePainter.playheadWidth)
        }
    }
}
