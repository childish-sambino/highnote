import HighnoteCore
import SwiftUI

/// A try of one part on an Ink panel in either appearance: the song's notes as flat bars and the moves between them as
/// thin lines, the stretches the singer was inside in Mint on both, and the singer's line in Voice. Faint ticks mark
/// where each lyric line starts, and a strip along the bottom says in the lyric's own first words which line is which.
///
/// Across 20 seconds and more there is a reading for every tenth of a point, so the plot is drawn a column for every two
/// points (`PlotColumns`), not a reading at a time. What is worked out for a plot, its pitch range and its paths, is kept
/// with the plot and its size, so drawing is filling and stroking paths that are already built.
struct SectionPlotView: View {
    /// Where the try's line is on its way to the screen.
    enum Status {
        case loading
        case ready
        case unavailable
    }

    /// Nil draws the Ink panel alone.
    let plot: ReportPlot?
    let status: Status
    /// Where each lyric line starts, and the few words that name it.
    let labels: [(start: Double, text: String)]
    /// How the try went, for VoiceOver.
    let outcome: SectionOutcome
    @State private var cache = PlotCache()

    nonisolated static let stripHeight: CGFloat = 18
    static let cornerRadius: CGFloat = 10
    static let labelGap: CGFloat = 6
    /// The plot has a column for every this many points of its width.
    nonisolated static let columnPoints: CGFloat = 2
    static let singerWidth: CGFloat = 2
    static let singerCasingWidth: CGFloat = 4
    /// The thin line the song's moves between notes are drawn with.
    static let connectorWidth: CGFloat = 1.5

    var body: some View {
        GeometryReader { geometry in
            let paths = cache.paths(for: plot, size: geometry.size)
            let span = plot.map { (from: $0.from, to: $0.to) }
            ZStack {
                Canvas { context, size in
                    Self.draw(&context, size: size, span: span, paths: paths, labels: labels)
                }
                overlay
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        // The desk is Ink in the dark appearance, so a hairline keeps the panel's edge.
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Theme.paper.opacity(0.12), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ReportCopy.plotLabel)
        .accessibilityValue(ReportCopy.plotValue(outcome))
    }

    @ViewBuilder private var overlay: some View {
        switch status {
        case .loading:
            HStack(spacing: Spacing.xs) {
                ProgressView().controlSize(.small)
                Text(ReportCopy.loadingTry).font(TypeScale.body)
            }
            .foregroundStyle(Theme.paper.opacity(Palette.secondaryOpacity))
            .environment(\.colorScheme, .dark)
        case .unavailable:
            Text(ReportCopy.plotUnavailable)
                .font(TypeScale.body)
                .foregroundStyle(Theme.paper.opacity(Palette.secondaryOpacity))
        case .ready:
            EmptyView()
        }
    }

    private static func draw(
        _ context: inout GraphicsContext, size: CGSize, span: (from: Double, to: Double)?, paths: PlotPaths?,
        labels: [(start: Double, text: String)]
    ) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.ink))
        guard let paths, let span else { return }

        // The lane is drawn in its own clip, so a line that runs off the range doesn't reach the strip of names.
        var lane = context
        lane.clip(to: Path(CGRect(origin: .zero, size: paths.lane)))
        lane.stroke(paths.grid, with: .color(Theme.paper.opacity(Palette.gridOpacity)), lineWidth: 1)
        let style = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        lane.fill(paths.band, with: .color(Theme.melody))
        lane.stroke(
            paths.connector, with: .color(Theme.melody.opacity(Palette.pastBandOpacity)), style: style(connectorWidth))
        // The Mint fills the bars' own ribbon and goes no further, and runs along the lines where the singer was inside
        // as they moved.
        var inside = lane
        inside.clip(to: paths.band)
        inside.fill(paths.mint, with: .color(Theme.mint))
        var moving = lane
        moving.clip(to: paths.mintMoves)
        moving.stroke(paths.connector, with: .color(Theme.mint), style: style(connectorWidth))
        lane.stroke(paths.singer, with: .color(Theme.ink), style: style(singerCasingWidth))
        lane.stroke(paths.singer, with: .color(Theme.voice), style: style(singerWidth))

        // A tick at each line's start through the whole plot, and its name in the strip below the lane, unless it
        // would run into the one before it or off the edge.
        var ticks = Path()
        var labelsEnd = -CGFloat.infinity
        for (start, text) in labels {
            let x = CGFloat((start - span.from) / (span.to - span.from)) * size.width
            guard x >= 0, x <= size.width else { continue }
            ticks.move(to: CGPoint(x: x, y: 0))
            ticks.addLine(to: CGPoint(x: x, y: size.height))
            let name = context.resolve(
                Text(text).font(TypeScale.axis).foregroundStyle(Theme.paper.opacity(Palette.secondaryOpacity)))
            let width = name.measure(in: CGSize(width: size.width, height: stripHeight)).width
            let left = x + Spacing.xxs
            guard left >= labelsEnd + labelGap, left + width <= size.width else { continue }
            context.draw(name, at: CGPoint(x: left, y: paths.lane.height + stripHeight / 2), anchor: .leading)
            labelsEnd = left + width
        }
        context.stroke(ticks, with: .color(Theme.paper.opacity(0.12)), lineWidth: 1)
    }
}

/// The paths a plot is drawn with at one size: the grid, the song's note bars, the Mint stretches of them, the thin
/// lines through the song's moves between notes and the columns of those where the singer was inside, and the singer's
/// line, all built from the plot's columns and its pitch range.
struct PlotPaths: Sendable {
    var lane: CGSize
    var grid: Path
    var band: Path
    var mint: Path
    var connector: Path
    /// The columns of the moves that are Mint, as full-height rectangles to clip the connector's Mint stroke to.
    var mintMoves: Path
    var singer: Path

    /// Fits the pitch range to the plot's notes, which sorts them, and builds the columns and the paths. Nil when the
    /// plot has no notes or no room.
    static func make(plot: ReportPlot, size: CGSize) -> PlotPaths? {
        let lane = CGSize(width: size.width, height: max(0, size.height - SectionPlotView.stripHeight))
        guard lane.width >= 1, lane.height > 0, plot.to > plot.from,
            let range = LaneRange.fitting(
                plot.midis, height: lane.height, minimumBandPoints: ReportPlot.minimumBandPoints)
        else { return nil }
        let columns = plot.columns(count: Int(lane.width / SectionPlotView.columnPoints))
        let x = { (time: Double) in CGFloat((time - plot.from) / (plot.to - plot.from)) * lane.width }
        let y = { (midi: Double) in CGFloat(1 - (midi - range.low) / range.span) * lane.height }
        let half = columns.columnSeconds / 2

        func ribbons(_ runs: [Range<Int>]) -> Path {
            var path = Path()
            for run in runs {
                let points = run.compactMap { column in
                    columns.band[column].map { PitchPoint(time: columns.center(of: column), midi: $0) }
                }
                var started = false
                BandRibbon.vertices(points, before: half, after: half) { time, midi in
                    let corner = CGPoint(x: x(time), y: y(midi))
                    if started { path.addLine(to: corner) } else { path.move(to: corner) }
                    started = true
                }
                if started { path.closeSubpath() }
            }
            return path
        }

        /// A line through the columns of each run that have a value. A run of one column is a short flat piece, so it
        /// still shows.
        func polyline(_ runs: [Range<Int>], values: [Double?]) -> Path {
            var path = Path()
            for run in runs {
                let points = run.compactMap { column in
                    values[column].map { CGPoint(x: x(columns.center(of: column)), y: y($0)) }
                }
                guard let first = points.first else { continue }
                if points.count == 1 {
                    path.move(to: CGPoint(x: x(columns.center(of: run.lowerBound) - half), y: first.y))
                    path.addLine(to: CGPoint(x: x(columns.center(of: run.lowerBound) + half), y: first.y))
                } else {
                    path.move(to: first)
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
            }
            return path
        }
        var mintMoves = Path()
        for run in columns.mintMoveRuns {
            let left = x(columns.start(of: run.lowerBound))
            mintMoves.addRect(
                CGRect(x: left, y: 0, width: x(columns.start(of: run.upperBound)) - left, height: lane.height))
        }

        return PlotPaths(
            lane: lane, grid: LanePainter.gridPath(size: lane, range: range, y: y), band: ribbons(columns.bandRuns),
            mint: ribbons(columns.mintRuns), connector: polyline(columns.connectors, values: columns.band),
            mintMoves: mintMoves, singer: polyline(columns.singerRuns, values: columns.singer))
    }
}

/// Keeps the paths of the plot on screen for its size, so a SwiftUI update that changes neither builds nothing.
@MainActor
final class PlotCache {
    private var key: (id: UUID, size: CGSize)?
    private var paths: PlotPaths?

    func paths(for plot: ReportPlot?, size: CGSize) -> PlotPaths? {
        guard let plot else {
            key = nil
            paths = nil
            return nil
        }
        if let key, key.id == plot.id, key.size == size { return paths }
        key = (plot.id, size)
        paths = PlotPaths.make(plot: plot, size: size)
        return paths
    }
}
