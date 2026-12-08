import Foundation

/// A plot's readings resampled to equal columns of time across its width, which is what the report plot draws. Across
/// 20 seconds and more a plot has a reading for every tenth of a point, so drawing them as they are gives a comb for a
/// held note with vibrato and a scribble for the singer. Matching, folding, and the lyric-line filter have all been
/// done on the readings already; the columns only say what to draw.
public struct PlotColumns: Sendable {
    public var from: Double
    public var to: Double
    /// Each column's song pitch: its note's pitch, or the line's where it moves between notes. Nil where nothing of the
    /// song is drawn.
    public var band: [Double?]
    /// Each column's singer pitch: the median of its own readings that are drawn, folded into the band's octave, nil
    /// where it has none.
    public var singer: [Double?]
    /// The columns drawn Mint: at least half of the counted, matched singer readings in them are inside.
    public var mint: [Bool]
    /// The columns with at least one counted, matched singer reading, which is where the singer was graded.
    public var matched: [Bool]
    /// Stretches of columns drawn as one note: a flat bar one semitone tall at the note's pitch.
    public var bandRuns: [Range<Int>]
    /// Stretches of columns the song's line moves through between notes, each drawn as a thin line through `band`. A
    /// stretch takes in the bar column on either side when it belongs to a note of the same stretch of the song's line,
    /// so the line reaches the bars.
    public var connectors: [Range<Int>]
    /// Stretches of columns with a singer pitch, broken at an empty column, at a jump of `PitchRuns.jumpSemitones` or
    /// more, and at a note change, so the line joins no note to the next while a held note's vibrato stays one stretch.
    public var singerRuns: [Range<Int>]
    /// The columns of `bandRuns` that are Mint, in runs.
    public var mintRuns: [Range<Int>]
    /// The Mint columns of the moves, in runs.
    public var mintMoveRuns: [Range<Int>]

    public var count: Int { band.count }
    public var columnSeconds: Double { (to - from) / Double(count) }

    public func start(of column: Int) -> Double { from + Double(column) * columnSeconds }
    public func center(of column: Int) -> Double { start(of: column) + columnSeconds / 2 }
}

extension ReportPlot {
    /// The share of a column's counted, matched singer readings that must be inside for it to be drawn Mint.
    public static let mintShare = 0.5
    /// A band column's pitch is the median over at least this much time around it, within the song note it sits in. A
    /// held note with vibrato at 5.5 Hz has a cycle of 0.18 s, so a column of a tenth of a second sees half a cycle and
    /// alternating columns would see the two halves, a comb of the vibrato's own height. A window of a cycle sees the
    /// note.
    public static let smoothingSeconds = 0.2
    /// A stretch of the song needs at least this many readings to take a column it didn't win. A pitch detector's slip
    /// of a reading or two is a stretch of its own, and drawing it would put a stub beside the note.
    static let minimumClaimingReadings = 4

    /// The plot in `count` equal columns of time.
    public func columns(count: Int) -> PlotColumns {
        let columns = max(1, count)
        let width = (to - from) / Double(columns)

        let (band, owners) = Self.bandPitches(pieces, from: from, width: width, count: columns)
        var drawnTimes: [Double] = []
        var drawnMidis: [Double] = []
        for run in trace.singer {
            for point in run {
                if let midi = point.midi {
                    drawnTimes.append(point.time)
                    drawnMidis.append(midi)
                }
            }
        }
        // The singer's column is what the column's own readings say, so the line is drawn where the Mint was decided.
        let singer = (0..<columns).map { column -> Double? in
            let (start, end) = Self.span(of: column, from: from, width: width, count: columns)
            let low = Self.first(drawnTimes, atLeast: start)
            let high = Self.first(drawnTimes, atLeast: end)
            return low < high ? Self.lowerMedian(drawnMidis[low..<high]) : nil
        }

        var counted = [Int](repeating: 0, count: columns)
        var inside = [Int](repeating: 0, count: columns)
        for index in self.singer.indices {
            guard self.counted[index], let match = trace.matches[index] else { continue }
            let column = Self.column(of: self.singer[index].time, from: from, width: width, count: columns)
            counted[column] += 1
            if match.inside { inside[column] += 1 }
        }
        let mint = (0..<columns).map { counted[$0] > 0 && Double(inside[$0]) >= Self.mintShare * Double(counted[$0]) }

        let bandRuns = Self.ownedRuns(owners) { pieces[$0].pitch != nil }.map(\.columns)
        let moves = Self.ownedRuns(owners) { pieces[$0].pitch == nil }
        let connectors = moves.map { move -> Range<Int> in
            let stretch = pieces[move.piece].stretch
            func joinsABar(_ column: Int) -> Bool {
                owners[column].map { pieces[$0].pitch != nil && pieces[$0].stretch == stretch } ?? false
            }
            let first = move.columns.lowerBound > 0 && joinsABar(move.columns.lowerBound - 1)
                ? move.columns.lowerBound - 1 : move.columns.lowerBound
            let end = move.columns.upperBound < columns && joinsABar(move.columns.upperBound)
                ? move.columns.upperBound + 1 : move.columns.upperBound
            return first..<end
        }
        return PlotColumns(
            from: from, to: to, band: band, singer: singer, mint: mint, matched: counted.map { $0 > 0 },
            bandRuns: bandRuns, connectors: connectors,
            singerRuns: Self.singerRuns(singer, lookahead: Int((Self.smoothingSeconds / width).rounded(.up))),
            mintRuns: Self.mintRuns(mint, in: bandRuns), mintMoveRuns: Self.mintRuns(mint, in: moves.map(\.columns)))
    }

    /// The columns of `runs` that are `mint`, in runs that break at the end of each of `runs`.
    private static func mintRuns(_ mint: [Bool], in runs: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for run in runs {
            var start: Int?
            for column in run {
                if mint[column] {
                    start = start ?? column
                } else if let began = start {
                    result.append(began..<column)
                    start = nil
                }
            }
            if let began = start { result.append(began..<run.upperBound) }
        }
        return result
    }

    /// The maximal stretches of neighboring columns owned by one piece, for the pieces `wanted` picks.
    private static func ownedRuns(_ owners: [Int?], where wanted: (Int) -> Bool) -> [(piece: Int, columns: Range<Int>)] {
        var result: [(piece: Int, columns: Range<Int>)] = []
        var open: (piece: Int, start: Int)?
        for column in owners.indices {
            let piece = owners[column].flatMap { wanted($0) ? $0 : nil }
            if let current = open, current.piece != piece {
                result.append((current.piece, current.start..<column))
                open = nil
            }
            if let piece, open == nil { open = (piece, column) }
        }
        if let current = open { result.append((current.piece, current.start..<owners.count)) }
        return result
    }

    private static func column(of time: Double, from: Double, width: Double, count: Int) -> Int {
        min(max(Int((time - from) / width), 0), count - 1)
    }

    /// The times a column covers. The last one has no end, so a reading at the plot's right edge is in it.
    private static func span(of column: Int, from: Double, width: Double, count: Int) -> (start: Double, end: Double) {
        let start = from + Double(column) * width
        return (start, column == count - 1 ? .infinity : start + width)
    }

    /// The first index of `times`, which is sorted, whose time is at least `time`.
    private static func first(_ times: [Double], atLeast time: Double) -> Int {
        var low = 0
        var high = times.count
        while low < high {
            let mid = (low + high) / 2
            if times[mid] < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// The lower middle one when there are two, so a column is always a pitch that was read and a note change never
    /// draws a pitch halfway between.
    static func lowerMedian(_ values: ArraySlice<Double>) -> Double {
        values.sorted()[(values.count - 1) / 2]
    }

    /// Each column's song pitch and the piece that owns it, nil where nothing of the song is drawn.
    ///
    /// A note owns the columns it has the most readings in, and its pitch is the note's own. Readings of the note next
    /// door never enter it, so a note change stays a step and a note of a tenth of a second isn't averaged away. A note
    /// that is the most in no column takes one of the columns it has readings in, from a note that has another or can
    /// move to one, so every note is drawn at least once where there are columns enough, even where a column is as long
    /// as the note. Moves fill the columns no note has readings in, each to the move with the most readings there, and
    /// a move's pitch is the median of the move within `smoothingSeconds` of the column's middle, or of the column
    /// itself when that is wider.
    private static func bandPitches(
        _ pieces: [MelodyPiece], from: Double, width: Double, count: Int
    ) -> (band: [Double?], owner: [Int?]) {
        let notes = pieces.indices.filter { pieces[$0].pitch != nil }
        let runs = notes.map { pieces[$0].points }
        var tallies: [[Int: Int]] = []
        var owner: [Int: Int] = [:]
        var best: [Int: Int] = [:]
        for (index, run) in runs.enumerated() {
            var tally: [Int: Int] = [:]
            for point in run { tally[column(of: point.time, from: from, width: width, count: count), default: 0] += 1 }
            tallies.append(tally)
            for (column, readings) in tally where readings > (best[column] ?? 0) {
                best[column] = readings
                owner[column] = index
            }
        }
        var owned = [Int](repeating: 0, count: runs.count)
        for index in owner.values { owned[index] += 1 }

        /// Gives `run`, which has no column, one of the columns it has readings in. Without one, a note shorter than a
        /// column that sits beside a longer note would be the most in no column and vanish from the plot.
        ///
        /// A column that belongs to another note can be taken only if that note keeps another column, or can itself be
        /// given one by the same search: a short chain of moves, ending in a note with a column to spare. `visited`
        /// holds the columns this search has looked at, so a search looks at each column once and ends. A note is
        /// entered only through the one column it has, so it is entered at most once, and a search costs at most one
        /// sort of each note's columns: time in the number of (note, column) pairs, times a log.
        func claim(_ run: Int, _ visited: inout Set<Int>) -> Bool {
            let readings = tallies[run]
            for column in readings.keys.sorted(by: { (readings[$0] ?? 0, -$0) > (readings[$1] ?? 0, -$1) }) {
                guard visited.insert(column).inserted else { continue }
                if let current = owner[column], current != run {
                    guard owned[current] > 1 || claim(current, &visited) else { continue }
                    owned[current] -= 1
                }
                owner[column] = run
                owned[run] += 1
                return true
            }
            return false
        }
        // A search is made for each note with no column, and no more than `count` of them. One that works gives a
        // different note a column, so no more than `count` can work, and a part with more notes than it has columns
        // can't show them all anyway. The searches also stop once every note that has a column has only one, since then
        // nothing can be taken. A part with any number of notes therefore costs at most `count` searches.
        var owning = owned.filter { $0 > 0 }.count
        var searches = 0
        for index in runs.indices where owned[index] == 0 && runs[index].count >= minimumClaimingReadings {
            guard owning < owner.count, searches < count else { break }
            searches += 1
            var visited = Set<Int>()
            if claim(index, &visited) { owning += 1 }
        }

        var owners = [Int?](repeating: nil, count: count)
        var result = [Double?](repeating: nil, count: count)
        for (column, run) in owner {
            owners[column] = notes[run]
            result[column] = pieces[notes[run]].pitch
        }

        // A move takes a column no note has readings in, the move with the most there, the earlier one on a tie.
        var moveBest = [Int](repeating: 0, count: count)
        for index in pieces.indices where pieces[index].pitch == nil {
            var tally: [Int: Int] = [:]
            for point in pieces[index].points {
                tally[column(of: point.time, from: from, width: width, count: count), default: 0] += 1
            }
            for (column, readings) in tally where readings > moveBest[column] {
                if let current = owners[column], pieces[current].pitch != nil { continue }
                owners[column] = index
                moveBest[column] = readings
            }
        }
        var moveTimes: [Int: [Double]] = [:]
        for column in owners.indices {
            guard let index = owners[column], pieces[index].pitch == nil else { continue }
            let times = moveTimes[index] ?? pieces[index].points.map(\.time)
            moveTimes[index] = times
            let (start, end) = span(of: column, from: from, width: width, count: count)
            let middle = start + width / 2
            let low = first(times, atLeast: min(start, middle - smoothingSeconds / 2))
            let high = first(times, atLeast: max(end, middle + smoothingSeconds / 2))
            guard low < high else { continue }
            result[column] = lowerMedian(pieces[index].points[low..<high].compactMap(\.midi)[...])
        }
        return (result, owners)
    }

    /// The singer's stretches of columns, broken at an empty column, at a jump of `PitchRuns.jumpSemitones` or more,
    /// and at a note change. A step of over a semitone between neighboring columns is vibrato, and doesn't break the
    /// line, when the line comes back to within a semitone of where it was before the step in one of the next
    /// `lookahead` columns, or has already been within a semitone of where the step lands in one of the `lookahead`
    /// columns before it. `lookahead` is about a vibrato's cycle (`smoothingSeconds`) of columns. A column holds a
    /// median of its own readings, so a held note sung with a vibrato of 0.7 semitone either way steps by up to twice
    /// that from column to column, and a plain one-semitone rule would break it at every step. Vibrato comes back and
    /// has been there; a note change does neither, so it breaks even when the new note is too short to say which.
    static func singerRuns(_ values: [Double?], lookahead: Int) -> [Range<Int>] {
        let reach = max(lookahead, 1)
        func near(_ column: Int, _ pitch: Double) -> Bool {
            values[column].map { abs($0 - pitch) <= PitchRuns.bandStepSemitones } == true
        }
        return runs(values) { _, _ in false }.flatMap { run -> [Range<Int>] in
            var pieces: [Range<Int>] = []
            var start = run.lowerBound
            for column in (run.lowerBound + 1)..<max(run.upperBound, run.lowerBound + 1) {
                guard let before = values[column - 1], let here = values[column] else { continue }
                let step = abs(here - before)
                var breaks = step >= PitchRuns.jumpSemitones
                if !breaks, step > PitchRuns.bandStepSemitones {
                    let comesBack = ((column + 1)..<min(column + 1 + reach, run.upperBound)).contains { near($0, before) }
                    let hasBeenThere = (max(run.lowerBound, column - 1 - reach)..<(column - 1)).contains { near($0, here) }
                    breaks = !comesBack && !hasBeenThere
                }
                if breaks {
                    pieces.append(start..<column)
                    start = column
                }
            }
            pieces.append(start..<run.upperBound)
            return pieces
        }
    }

    /// Stretches of neighboring columns that have a value, broken where `breaks` says two neighbors are too far apart.
    private static func runs(_ values: [Double?], breaks: (Double, Double) -> Bool) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start: Int?
        for column in values.indices {
            guard let value = values[column] else {
                if let began = start { result.append(began..<column) }
                start = nil
                continue
            }
            if let began = start, let last = values[column - 1], breaks(last, value) {
                result.append(began..<column)
                start = column
            } else if start == nil {
                start = column
            }
        }
        if let began = start { result.append(began..<values.count) }
        return result
    }
}
