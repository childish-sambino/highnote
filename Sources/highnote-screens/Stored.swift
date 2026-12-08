import Foundation
import HighnoteCore

/// The report of a take saved on this Mac, drawn by the app's own views, for judging the plot on real singing. It reads
/// a song folder's `history.json`, `melody.json`, and `takes/<take id>.json`, decoding them itself, and writes nothing
/// there. The renders carry no real title or lyrics: the track is renamed, and each lyric line is named by its part and
/// its place in it.
@MainActor
enum Stored {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// One state per part the take has a result for, named `part-<section id>`, each with that part selected. `take`
    /// is a take ID from the history, or nil for its newest take.
    static func states(folder: URL, take: String?) throws -> [ScreenState] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: folder.appending(path: "history.json")),
            var history = try? decoder.decode(SongHistory.self, from: data)
        else { throw Failure(description: "history.json in that folder couldn't be read") }

        let chosen: TakeSummary?
        if let take {
            chosen = UUID(uuidString: take).flatMap { id in history.takes.first { $0.id == id } }
        } else {
            chosen = history.takes.last
        }
        guard let chosen else { throw Failure(description: "no such take in history.json") }

        let tracksFile = folder.appending(path: "takes").appending(path: "\(chosen.id.uuidString).json")
        guard let tracksData = try? Data(contentsOf: tracksFile),
            let tracks = try? decoder.decode(TakeTracks.self, from: tracksData)
        else { throw Failure(description: "that take's readings couldn't be read") }

        var melody: LearnedMelody?
        if let melodyData = try? Data(contentsOf: folder.appending(path: "melody.json")) {
            melody = try? JSONDecoder().decode(LearnedMelody.self, from: melodyData)
        }
        if melody == nil {
            print("stored: no learned melody, so tries graded against it show as unavailable")
        }

        var track = history.track
        track.title = "Stored Song"
        track.artist = "A stored take"
        track.album = ""
        history.track = track
        history.takes = [chosen]

        let entries = history.sections.flatMap { section in
            section.lines.enumerated().map { LyricEntry(time: $1.start, text: "Part \(section.id + 1) line \($0 + 1)") }
        }
        let comparisonHistory = history
        let learned = melody
        // The report opens on its first part with no retry behind it, so that part is shown the way a first look at the
        // report shows it, and every other part is selected as a retry of it is.
        let opening = history.sections.first?.id

        for result in chosen.results where result.outcome != .noMelody {
            report(result, in: history, tracks: tracks, melody: melody, alignment: chosen.alignment)
        }

        return chosen.results.filter { $0.outcome != .noMelody }.map { result in
            ScreenState(name: "part-\(result.section)") {
                let screen = FixtureScreen()
                screen.nowPlaying = track
                screen.report = TakeReport(history: comparisonHistory, lyricEntries: entries)
                screen.songHistory = comparisonHistory
                screen.takeTracks = [chosen.id: tracks]
                screen.melody = learned
                screen.melodyTrack = track
                screen.vocalModel = .ready
                if result.section != opening {
                    screen.lastRetrySection = result.section
                    screen.lastComparison = comparisonHistory.comparison(section: result.section)
                }
                return screen
            }
        }
    }

    /// Heights of the plot's lane, in points, at the short window: the plot is 150 points tall there at the least, less
    /// the strip of line names.
    private static let shortLanes: [Double] = [132, 152]

    /// Prints what the plot of one part holds, so the notes and slips of a stored take can be checked without reading
    /// the picture: how much of the song's line is drawn as notes, moves, and left out, how many singer readings are
    /// left off as slips, and how much of the song's line falls outside the pitch range at a short lane.
    private static func report(
        _ result: SectionResult, in history: SongHistory, tracks: TakeTracks, melody: LearnedMelody?, alignment: Double?
    ) {
        guard let section = history.sections.first(where: { $0.id == result.section }) else { return }
        var learned: [SongPoint]?
        if result.melody == .learned {
            guard let melody, melody.covers(SongSpan(section.start, section.end)) else {
                print("part \(section.id): graded against the melody, and there is none to draw it against")
                return
            }
            learned = melody.points(from: section.start - 1, to: section.end + 1, threshold: MelodyLine.threshold)
        }
        let plot = ReportPlot.make(
            section: section, singer: tracks.singer, target: tracks.target, learned: learned, alignment: alignment ?? 0)
        let line = Double(max(plot.trace.line.count, 1))
        let notes = plot.pieces.filter { $0.pitch != nil }.reduce(0) { $0 + $1.points.count }
        let moves = plot.pieces.filter { $0.pitch == nil }.reduce(0) { $0 + $1.points.count }
        let voiced = plot.singer.filter { $0.midi != nil }.count
        let slips = plot.slips.filter { $0 }.count
        func percent(_ count: Int, of total: Double) -> String { String(format: "%.0f%%", 100 * Double(count) / total) }
        print(
            "part \(section.id): \(plot.pieces.filter { $0.pitch != nil }.count) notes hold \(percent(notes, of: line)) of "
                + "the song's line and moves \(percent(moves, of: line)), \(Int(line) - notes - moves) frames left out as "
                + "fragments; \(slips) of \(voiced) voiced singer readings left off as slips "
                + "(\(percent(slips, of: Double(max(voiced, 1)))))")
        var outside: [String] = []
        for lane in shortLanes {
            for minimum in [LaneRange.minimumBandPoints, ReportPlot.minimumBandPoints] {
                guard let range = LaneRange.fitting(plot.midis, height: lane, minimumBandPoints: minimum) else { continue }
                let out = plot.midis.filter { $0 < range.low || $0 > range.high }.count
                outside.append(
                    "lane \(Int(lane)) band \(Int(minimum)): \(percent(out, of: Double(max(plot.midis.count, 1))))")
            }
        }
        // The half and full sizes give the plot about 322 points of lane, where the thinner band changes the range only
        // for a part more than about 20 semitones tall.
        let sameAtTallSizes = LaneRange.fitting(plot.midis, height: 322)
            == LaneRange.fitting(plot.midis, height: 322, minimumBandPoints: ReportPlot.minimumBandPoints)
        outside.append("lane 322 range unchanged: \(sameAtTallSizes)")
        print("part \(section.id): song frames outside the range at the short size, " + outside.joined(separator: ", "))
    }
}
