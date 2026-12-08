import Foundation

/// What the report card's plot draws for one try of one part: the song's band, the part of it the singer was inside,
/// and the singer's line folded into the band's octave, all in song time.
public struct ReportPlot: Sendable {
    /// Seconds shown before the part starts and after it ends.
    public static let marginSeconds = 1.0
    /// The thinnest the band is allowed to be in the plot, in points, which is thinner than the lane's
    /// (`LaneRange.minimumBandPoints`): a report plot is read at rest and may be as short as about 130 points, where a
    /// part an octave and a half tall needs the thinner band to show whole.
    public static let minimumBandPoints = 8.0

    /// Tells one built plot from another, so what is worked out for a plot at a size can be kept with it.
    public let id = UUID()
    /// The song times at the plot's left and right edges.
    public var from: Double
    public var to: Double
    public var trace: BandTrace
    /// The singer's readings in view, in the song's time frame, which `trace.matches` and `trace.shifts` index into.
    public var singer: [PitchPoint]
    /// Which of those readings count toward the grade: the ones inside a lyric line of the part.
    public var counted: [Bool]
    public var lines: [LineWindow]
    /// The notes the plot's pitch range is fitted to: the song's, or the singer's when the song has none in view.
    public var midis: [Double]
    /// The song's line in view as notes and moves, which `columns(count:)` draws. Worked out once per plot, since it
    /// doesn't depend on the width.
    public var pieces: [MelodyPiece]
    /// One entry per reading of `singer`: the slips of the pitch detector (`SingerSlips`) the drawn line leaves out.
    /// `trace.matches`, `counted`, and Mint still count them.
    public var slips: [Bool]

    /// The plot of a try of `section`. `singer` and `target` are the take's own lines in its song time. `learned`,
    /// when the try was graded against the song's learned melody, is that melody's line over the part and is drawn in
    /// place of `target`, and then `alignment` moves the singer onto the melody's time, as the grader did. A try graded
    /// against the mix has no alignment, so the singer stays where the take put it.
    ///
    /// The plot paints `columns(count:)`, which draws the song's line as notes and moves (`MelodyNotes`) and whose Mint
    /// is decided from the readings that count toward the grade: those inside a lyric line of the part, matched by the
    /// grader's own matcher. The singer's line leaves out the slips of the pitch detector, which the grade still counts.
    /// The trace has no hit runs, which are for the lane.
    public static func make(
        section: SongSection, singer: [SongPoint], target: [SongPoint], learned: [SongPoint]?, alignment: Double
    ) -> ReportPlot {
        let from = section.start - marginSeconds
        let to = section.end + marginSeconds
        let shift = learned == nil ? 0 : alignment
        let singerPoints = singer.compactMap { point -> PitchPoint? in
            let time = point.song + shift
            return time >= from && time <= to ? PitchPoint(time: time, midi: point.midi) : nil
        }
        let targetPoints = (learned ?? target).compactMap { point -> PitchPoint? in
            point.song >= from && point.song <= to ? PitchPoint(time: point.song, midi: point.midi) : nil
        }
        let lines = section.lines
        let isCounted: (Double) -> Bool = { time in lines.contains { $0.start <= time && time < $0.end } }
        var trace = BandTrace.make(
            singer: singerPoints, target: targetPoints, visible: from...to, hitsThrough: -.infinity)
        let slips = SingerSlips.find(singerPoints, matches: trace.matches, shifts: trace.shifts, line: trace.line)
        if slips.contains(true) {
            trace.singer = PitchRuns.singer(singerPoints, shifts: zip(trace.shifts, slips).map { $1 ? nil : $0 })
        }
        let song = targetPoints.compactMap(\.midi)
        return ReportPlot(
            from: from, to: to, trace: trace, singer: singerPoints, counted: singerPoints.map { isCounted($0.time) },
            lines: lines, midis: song.isEmpty ? singerPoints.compactMap(\.midi) : song,
            pieces: MelodyNotes.pieces(targetPoints), slips: slips)
    }

    /// Which song line a try is plotted against.
    public enum Line: Hashable, Sendable {
        /// The take's own line, which the try was graded against.
        case own
        /// The song's learned melody over the part.
        case learned
        /// The try was graded against the learned melody, which is still on its way to the screen.
        case loading
        /// The try was graded against the learned melody, and there isn't one to draw it against. Plotting it against
        /// the take's own line would show a different grade from the one the report gives.
        case unavailable
    }

    /// The line to plot a try against. `melodyLoaded` is that the lookup for the song's learned melody has finished,
    /// whether or not it found one, and `covers` that the melody found covers the part.
    public static func line(graded: MelodySource, melodyLoaded: Bool, covers: Bool) -> Line {
        switch graded {
        case .mix: .own
        case .learned: !melodyLoaded ? .loading : covers ? .learned : .unavailable
        }
    }
}
