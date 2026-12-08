import HighnoteCore
import SwiftUI

/// Draws a stretch of pitch against the song: the song's line as a band one semitone tall, the part of it the singer
/// was inside in Mint, the singer's line on top, and the dot at the playhead. The lane draws a window that scrolls with
/// the playhead, and the report plot draws a part of the song with no playhead.
public enum LanePainter {
    public struct Scene {
        public var trace: BandTrace
        public var range: PitchRange
        /// The times at the left and right edges.
        public var from: Double
        public var to: Double
        /// The time of the playhead. Nil draws everything as upcoming, with no playhead and no dot.
        public var playhead: Double?
        public var head: HeadDot?
        /// The octave note's text, while it is up.
        public var note: String?
    }

    static let headInsideDiameter: CGFloat = 18
    static let headOutsideDiameter: CGFloat = 16
    static let headRing: CGFloat = 2
    static let singerWidth: CGFloat = 3
    static let singerCasingWidth: CGFloat = 6
    static let playheadWidth: CGFloat = 1.5

    static func draw(_ context: inout GraphicsContext, size: CGSize, scene: Scene) {
        let width = size.width
        let height = size.height
        guard usable(scene, size: size) else { return }
        let range = scene.range
        let x = xMap(scene, width: width)
        let y = yMap(range, height: height)
        let playheadX = scene.playhead.map(x)

        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.ink))
        drawGrid(&context, size: size, range: range, y: y)

        // One path for every ribbon, filled with nonzero winding, so where ribbons overlap the band is one shape and a
        // faded band isn't doubled up.
        let paths = buildPaths(scene, size: size)
        if let playheadX {
            var past = context
            past.clip(to: Path(CGRect(x: 0, y: 0, width: playheadX, height: height)))
            past.fill(paths.band, with: .color(Theme.melody.opacity(Palette.pastBandOpacity)))
            // A hit never paints outside the band, whatever the shape of the stretch it ends in.
            past.clip(to: paths.band)
            past.fill(paths.hits, with: .color(Theme.mint))
            var upcoming = context
            upcoming.clip(to: Path(CGRect(x: playheadX, y: 0, width: width - playheadX, height: height)))
            upcoming.fill(paths.band, with: .color(Theme.melody))
        } else {
            context.fill(paths.band, with: .color(Theme.melody))
            var inside = context
            inside.clip(to: paths.band)
            inside.fill(paths.hits, with: .color(Theme.mint))
        }

        context.stroke(
            paths.singer, with: .color(Theme.ink),
            style: StrokeStyle(lineWidth: singerCasingWidth, lineCap: .round, lineJoin: .round))
        context.stroke(
            paths.singer, with: .color(Theme.voice),
            style: StrokeStyle(lineWidth: singerWidth, lineCap: .round, lineJoin: .round))

        if let playheadX {
            if let head = scene.head { drawHead(&context, head, x: playheadX, y: y(head.midi), height: height) }
            var line = Path()
            line.move(to: CGPoint(x: playheadX, y: 0))
            line.addLine(to: CGPoint(x: playheadX, y: height))
            context.stroke(line, with: .color(Theme.paper.opacity(Palette.playheadOpacity)), lineWidth: playheadWidth)
        }

        if let note = scene.note { drawNote(&context, note, size: size) }
    }

    /// The scene can be drawn: a lane with some size, a time span that runs forward, and a pitch range with a height.
    private static func usable(_ scene: Scene, size: CGSize) -> Bool {
        size.width > 0 && size.height > 0 && scene.to > scene.from && scene.range.low.isFinite
            && scene.range.high.isFinite && scene.range.span > 0
    }

    private static func xMap(_ scene: Scene, width: CGFloat) -> (Double) -> CGFloat {
        { time in CGFloat((time - scene.from) / (scene.to - scene.from)) * width }
    }

    private static func yMap(_ range: PitchRange, height: CGFloat) -> (Double) -> CGFloat {
        { midi in CGFloat(1 - (midi - range.low) / range.span) * height }
    }

    private struct Paths {
        var band: Path
        var hits: Path
        var singer: Path
    }

    private static func buildPaths(_ scene: Scene, size: CGSize) -> Paths {
        let x = xMap(scene, width: size.width)
        let y = yMap(scene.range, height: size.height)
        let reach = TakeScorer.matchWindow
        return Paths(
            band: ribbons(scene.trace.band.map { ($0, reach, reach) }, x: x, y: y),
            hits: ribbons(scene.trace.hits.map { ($0.points, $0.before, $0.after) }, x: x, y: y),
            singer: lines(scene.trace.singer, x: x, y: y))
    }

    /// Builds the paths a frame is drawn with, without drawing them, so the cost of building them can be timed. Returns
    /// whether the song's band has any pieces in view.
    public static func buildPaths(for scene: Scene, size: CGSize) -> Bool {
        guard usable(scene, size: size) else { return false }
        return !buildPaths(scene, size: size).band.isEmpty
    }

    /// A line at every semitone, with no labels.
    private static func drawGrid(
        _ context: inout GraphicsContext, size: CGSize, range: PitchRange, y: (Double) -> CGFloat
    ) {
        context.stroke(gridPath(size: size, range: range, y: y), with: .color(Theme.paper.opacity(Palette.gridOpacity)), lineWidth: 1)
    }

    /// A horizontal line at every semitone in view. A range that isn't a real pitch range has none, which also keeps
    /// the integer conversions from trapping.
    static func gridPath(size: CGSize, range: PitchRange, y: (Double) -> CGFloat) -> Path {
        var grid = Path()
        guard range.low.isFinite, range.high.isFinite, range.low > -1_000, range.high < 1_000, range.high >= range.low
        else { return grid }
        for note in Int(range.low.rounded(.up))...max(Int(range.low.rounded(.up)), Int(range.high.rounded(.down))) {
            grid.move(to: CGPoint(x: 0, y: y(Double(note))))
            grid.addLine(to: CGPoint(x: size.width, y: y(Double(note))))
        }
        return grid
    }

    /// Every run as a ribbon one semitone tall, as `BandRibbon` gives its corners, each reaching `before` and `after`
    /// seconds past its first and last readings.
    private static func ribbons(
        _ runs: [(run: [PitchPoint], before: Double, after: Double)], x: (Double) -> CGFloat, y: (Double) -> CGFloat
    ) -> Path {
        var path = Path()
        for (run, before, after) in runs {
            var started = false
            BandRibbon.vertices(run, before: before, after: after) { time, midi in
                let corner = CGPoint(x: x(time), y: y(midi))
                if started { path.addLine(to: corner) } else { path.move(to: corner) }
                started = true
            }
            if started { path.closeSubpath() }
        }
        return path
    }

    /// Every run as a polyline. A run of one reading is a flat piece of 10 ms so it still shows.
    private static func lines(_ runs: [[PitchPoint]], x: (Double) -> CGFloat, y: (Double) -> CGFloat) -> Path {
        var path = Path()
        for run in runs {
            guard let start = run.first, let end = run.last, let first = start.midi, let last = end.midi else { continue }
            path.move(to: CGPoint(x: x(start.time), y: y(first)))
            for point in run {
                if let midi = point.midi { path.addLine(to: CGPoint(x: x(point.time), y: y(midi))) }
            }
            if run.count == 1 { path.addLine(to: CGPoint(x: x(end.time + 0.01), y: y(last))) }
        }
        return path
    }

    /// Inside, a Mint dot with a Paper ring; outside, or with nothing to compare to, a plain Voice dot a little smaller.
    /// The ring and the size say it when the color doesn't.
    private static func drawHead(_ context: inout GraphicsContext, _ head: HeadDot, x: CGFloat, y: CGFloat, height: CGFloat) {
        var layer = context
        layer.opacity = head.opacity
        let inside = head.state == .inside
        let diameter = inside ? headInsideDiameter : headOutsideDiameter
        let radius = diameter / 2
        let center = CGPoint(x: x, y: min(max(y, radius), height - radius))
        let dot = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: diameter, height: diameter))
        layer.fill(dot, with: .color(inside ? Theme.mint : Theme.voice))
        if inside {
            let ring = Path(
                ellipseIn: CGRect(
                    x: center.x - radius + headRing / 2, y: center.y - radius + headRing / 2,
                    width: diameter - headRing, height: diameter - headRing))
            layer.stroke(ring, with: .color(Theme.paper), lineWidth: headRing)
        }
    }

    /// The octave note, top-leading, on a backing of Ink so it reads over the band. A range fitted to a take on a learned
    /// song leaves two semitones above the melody's 98th-percentile note, which keeps the band from the note's corner,
    /// unless it was cut to keep the band thick. The live line's range leaves no such room, and the loudest notes of a
    /// fitted range can reach it, so the backing is what the note relies on.
    private static func drawNote(_ context: inout GraphicsContext, _ note: String, size: CGSize) {
        let text = context.resolve(
            Text(note).font(.system(size: 15, weight: .medium, design: .rounded)).foregroundStyle(
                Theme.paper.opacity(Palette.secondaryOpacity)))
        let measured = text.measure(in: CGSize(width: size.width, height: size.height))
        let inset = Spacing.xs
        let padding = Spacing.xxs
        let box = CGRect(
            x: inset, y: inset, width: measured.width + 2 * padding, height: measured.height + 2 * padding)
        context.fill(Path(roundedRect: box, cornerRadius: 6), with: .color(Theme.ink.opacity(0.85)))
        context.draw(text, at: CGPoint(x: inset + padding, y: inset + padding), anchor: .topLeading)
    }
}
