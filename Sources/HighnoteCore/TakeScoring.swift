import Foundation

public enum GradeLevel: String, Codable, Sendable {
    case spotOn
    case close
    case gettingThere
    case workOnIt
}

public struct SectionGrade: Codable, Sendable, Equatable {
    /// The share of heard readings within 50 cents of the song's note, octaves folded.
    public var inTune: Double
    /// The share within 100 cents.
    public var close: Double
    /// The median offset in cents, negative for flat.
    public var medianCents: Double
    /// The share of the readings the song called for that the mic heard as voiced.
    public var coverage: Double
    /// How many readings were matched against the song.
    public var pairs: Int
    public var level: GradeLevel

    public init(inTune: Double, close: Double, medianCents: Double, coverage: Double, pairs: Int, level: GradeLevel) {
        self.inTune = inTune
        self.close = close
        self.medianCents = medianCents
        self.coverage = coverage
        self.pairs = pairs
        self.level = level
    }
}

public enum SectionOutcome: Codable, Sendable, Equatable {
    case graded(SectionGrade)
    case couldntHear(coverage: Double)
    case noMelody
    case notSung
}

/// What a section's lyric lines held, before it is judged.
public struct SectionMeasure: Sendable, Equatable {
    /// How much voiced melody the song has inside the lines.
    public var melodySeconds: Double
    /// Singer readings inside the lines that have a voiced song reading beside them.
    public var expected: Int
    /// Those that are voiced too.
    public var covered: Int
    public var inTune: Double
    public var close: Double
    public var medianCents: Double?
}

/// Grades a take's singer readings against its song readings, section by section. Everything is in song time.
public enum TakeScorer {
    /// A singer reading matches a song reading this close in time.
    public static let matchWindow = 0.030
    public static let inTuneCents = 50.0
    public static let closeCents = 100.0
    public static let minimumCoverage = 0.25
    public static let minimumPairs = 150
    public static let minimumMelodySeconds = 1.5
    public static let targetFrameSeconds = 0.01
    /// A median offset this large reads as sharp or flat.
    public static let leanCents = 20.0
    /// How far short of a section's edge a take may fall and still count as having covered it. A take lands a few
    /// hundredths of a second past where it was asked to start and stops a little before the song ends.
    public static let coverageSlackSeconds = 0.5

    /// An offset in cents folded into -600...600, so a note an octave away counts as on pitch.
    public static func fold(_ cents: Double) -> Double {
        (((cents + 600).truncatingRemainder(dividingBy: 1200)) + 1200).truncatingRemainder(dividingBy: 1200) - 600
    }

    /// Measures one pass over the singer readings inside the section's lines. `singer` and `target` must be sorted
    /// by song time.
    public static func measure(_ section: SongSection, singer: [SongPoint], target: [SongPoint]) -> SectionMeasure {
        func inside(_ song: Double) -> Bool {
            section.lines.contains { $0.start <= song && song < $0.end }
        }
        let voiced = VoicedLine(songPoints: target)
        let melodyFrames = voiced.times.filter { inside($0) }.count

        var expected = 0
        var covered = 0
        var cents: [Double] = []
        for reading in singer where inside(reading.song) {
            guard let note = voiced.nearest(to: reading.song) else { continue }
            expected += 1
            if let midi = reading.midi {
                covered += 1
                cents.append(fold((midi - voiced.midis[note]) * 100))
            }
        }

        let share = { (limit: Double) in
            cents.isEmpty ? 0 : Double(cents.filter { abs($0) <= limit }.count) / Double(cents.count)
        }
        return SectionMeasure(
            melodySeconds: Double(melodyFrames) * targetFrameSeconds, expected: expected, covered: covered,
            inTune: share(inTuneCents), close: share(closeCents), medianCents: median(cents))
    }

    /// How a section went, or that the take never covered it.
    public static func outcome(
        _ section: SongSection, singer: [SongPoint], target: [SongPoint], songStart: Double, songEnd: Double
    ) -> SectionOutcome {
        guard songStart <= section.start + coverageSlackSeconds, songEnd >= section.end - coverageSlackSeconds else {
            return .notSung
        }
        let measure = measure(section, singer: singer, target: target)
        guard measure.melodySeconds >= minimumMelodySeconds else { return .noMelody }
        let coverage = measure.expected == 0 ? 0 : Double(measure.covered) / Double(measure.expected)
        guard coverage >= minimumCoverage, measure.covered >= minimumPairs, let median = measure.medianCents else {
            return .couldntHear(coverage: coverage)
        }
        let level: GradeLevel =
            measure.inTune >= 0.70 ? .spotOn : measure.inTune >= 0.50 ? .close : measure.inTune >= 0.30 ? .gettingThere : .workOnIt
        return .graded(
            SectionGrade(
                inTune: measure.inTune, close: measure.close, medianCents: median, coverage: coverage,
                pairs: measure.covered, level: level))
    }

    public static func outcome(_ section: SongSection, record: TakeRecord) -> SectionOutcome {
        outcome(
            section, singer: record.singer, target: record.target, songStart: record.songStart,
            songEnd: record.songEnd)
    }

    public static func outcome(
        _ section: SongSection, record: TakeRecord, melody: LearnedMelody, alignment: Double, threshold: Double
    ) -> SectionOutcome {
        outcome(
            section, singer: record.singer, songStart: record.songStart, songEnd: record.songEnd, melody: melody,
            alignment: alignment, threshold: threshold)
    }

    /// How a section went against the song's learned melody. The take's song time is the melody's minus `alignment`,
    /// so the singer's readings and the take's span are shifted onto the melody's time.
    public static func outcome(
        _ section: SongSection, singer: [SongPoint], songStart: Double, songEnd: Double, melody: LearnedMelody,
        alignment: Double, threshold: Double
    ) -> SectionOutcome {
        let low = section.start - coverageSlackSeconds
        let high = section.end + coverageSlackSeconds
        let shifted = singer.compactMap { reading -> SongPoint? in
            let song = reading.song + alignment
            return song >= low && song <= high ? SongPoint(song: song, midi: reading.midi) : nil
        }
        let target = melody.points(from: section.start - 0.1, to: section.end + 0.1, threshold: threshold)
        return outcome(section, singer: shifted, target: target, songStart: songStart + alignment, songEnd: songEnd + alignment)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

/// One part of the song and how the latest take that covered it went.
public struct SectionRow: Sendable, Identifiable {
    public var section: SongSection
    public var outcome: SectionOutcome
    /// The take that produced the outcome, nil for a part that wasn't sung.
    public var take: UUID?
    /// What the outcome was graded against.
    public var melody: MelodySource

    public var id: Int { section.id }

    public init(section: SongSection, outcome: SectionOutcome, take: UUID?, melody: MelodySource = .mix) {
        self.section = section
        self.outcome = outcome
        self.take = take
        self.melody = melody
    }
}

/// The newest outcome for every part of a song.
public struct TakeReport: Sendable {
    public var track: TrackInfo
    public var source: SectionsSource
    /// In song order.
    public var rows: [SectionRow]
    public var songStart: Double
    public var songEnd: Double
    /// The synced lyrics the parts were cut from, kept with the report so its labels stay its own.
    public var lyricEntries: [LyricEntry]
    /// What kind of take `songStart` and `songEnd` belong to.
    public var latestKind: TakeKind

    public init(
        track: TrackInfo, source: SectionsSource, rows: [SectionRow], songStart: Double, songEnd: Double,
        lyricEntries: [LyricEntry] = [], latestKind: TakeKind = .fullRun(from: 0)
    ) {
        self.track = track
        self.source = source
        self.rows = rows
        self.songStart = songStart
        self.songEnd = songEnd
        self.lyricEntries = lyricEntries
        self.latestKind = latestKind
    }

    /// No part has been sung in any take.
    public var nothingSung: Bool {
        rows.allSatisfy { $0.outcome == .notSung }
    }

    /// Where the latest take stopped, when it was a full run that ended before the song did, so the parts after it
    /// aren't graded yet. Nil when no part was sung at all, since the summary already says where the take stopped.
    public var stoppedEarlyAt: Double? {
        guard case .fullRun = latestKind, songEnd + 1 < track.duration, !nothingSung else { return nil }
        return songEnd
    }

    /// The part after `section` in practice order, wrapping from the last back to the first, so pressing through
    /// visits every part. Nil when there is no other part.
    public func nextPart(after section: Int) -> Int? {
        let order = Self.practiceOrder(rows)
        guard order.count > 1, let index = order.firstIndex(where: { $0.id == section }) else { return nil }
        return order[(index + 1) % order.count].id
    }

    /// Weakest graded parts first, then parts Highnote couldn't hear, parts without a melody, and parts not sung.
    /// Each group keeps song order apart from the grades.
    public static func practiceOrder(_ rows: [SectionRow]) -> [SectionRow] {
        func rank(_ row: SectionRow) -> Int {
            switch row.outcome {
            case .graded: 0
            case .couldntHear: 1
            case .noMelody: 2
            case .notSung: 3
            }
        }
        func inTune(_ row: SectionRow) -> Double {
            if case .graded(let grade) = row.outcome { return grade.inTune }
            return 0
        }
        return rows.sorted {
            (rank($0), inTune($0), $0.section.start) < (rank($1), inTune($1), $1.section.start)
        }
    }
}
