import Foundation
import os

/// The line a result was graded against.
public enum MelodySource: String, Codable, Sendable {
    /// The song's line as the app heard it live on the mix, instruments included.
    case mix
    /// The song's learned melody.
    case learned
}

/// How one part of a song went in one take.
public struct SectionResult: Codable, Sendable, Equatable {
    public var section: Int
    public var outcome: SectionOutcome
    /// What `outcome` was graded against. A file from before melodies were learned has none, and reads as the mix.
    public var melody: MelodySource

    public init(section: Int, outcome: SectionOutcome, melody: MelodySource = .mix) {
        self.section = section
        self.outcome = outcome
        self.melody = melody
    }

    private enum CodingKeys: String, CodingKey {
        case section, outcome, melody
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        section = try container.decode(Int.self, forKey: .section)
        outcome = try container.decode(SectionOutcome.self, forKey: .outcome)
        melody = try container.decodeIfPresent(MelodySource.self, forKey: .melody) ?? .mix
    }
}

/// What a saved take keeps besides its readings: when it ran, how far it got, and how each part it covered went.
/// A part the take didn't cover has no result.
public struct TakeSummary: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var date: Date
    public var kind: TakeKind
    public var songStart: Double
    public var songEnd: Double
    public var results: [SectionResult]
    /// Seconds to add to the take's song time to get the learned melody's: the results graded against the melody
    /// used that shift. Nil when the take wasn't lined up with a melody. Results graded against the melody with no
    /// alignment were graded as the song's clock placed the take, an error of up to about 50 ms.
    public var alignment: Double?

    public init(
        id: UUID, date: Date, kind: TakeKind, songStart: Double, songEnd: Double, results: [SectionResult],
        alignment: Double? = nil
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.songStart = songStart
        self.songEnd = songEnd
        self.results = results
        self.alignment = alignment
    }
}

/// A take's two pitch lines in song time, which is all a take keeps of what it heard.
public struct TakeTracks: Codable, Sendable, Equatable {
    public var singer: [SongPoint]
    public var target: [SongPoint]

    public init(singer: [SongPoint], target: [SongPoint]) {
        self.singer = singer
        self.target = target
    }
}

/// One take's outcome for one part.
public struct SectionAttempt: Sendable, Equatable, Identifiable {
    public var take: TakeSummary
    public var outcome: SectionOutcome
    public var melody: MelodySource

    public var id: UUID { take.id }
}

/// The newest outcome for a part beside the newest graded one before it.
public struct SectionComparison: Sendable, Equatable {
    public var section: Int
    public var latest: SectionOutcome
    public var latestTake: UUID
    /// The newest graded outcome from a take before the latest one.
    public var previous: SectionGrade?
    public var previousTake: UUID?
    /// Percentage points of in-tune share gained, when both outcomes are graded. Negative when the latest is lower.
    public var changePoints: Double?
}

/// Everything saved about one song: its parts, fixed at the first take so outcomes stay comparable, and the
/// outcomes of every take, oldest first. It holds numbers and the song's own title, artist, and album, never
/// audio and never lyrics.
public struct SongHistory: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version = SongHistory.currentVersion
    public var track: TrackInfo
    public var source: SectionsSource
    public var sections: [SongSection]
    public var takes: [TakeSummary]

    public init(track: TrackInfo, source: SectionsSource, sections: [SongSection], takes: [TakeSummary] = []) {
        self.track = track
        self.source = source
        self.sections = sections
        self.takes = takes
    }

    /// Every take that has a result for the part, newest first.
    public func attempts(section: Int) -> [SectionAttempt] {
        takes.reversed().compactMap { take in
            take.results.first { $0.section == section }.map {
                SectionAttempt(take: take, outcome: $0.outcome, melody: $0.melody)
            }
        }
    }

    public func latest(section: Int) -> (TakeSummary, SectionOutcome)? {
        attempts(section: section).first.map { ($0.take, $0.outcome) }
    }

    /// The newest outcome for a part beside the newest graded one before it that was graded against the same line,
    /// since a grade against the mix and one against the learned melody don't measure the same thing.
    public func comparison(section: Int) -> SectionComparison? {
        let attempts = attempts(section: section)
        guard let latest = attempts.first else { return nil }
        let earlier = attempts.dropFirst().compactMap { attempt -> (grade: SectionGrade, take: UUID)? in
            guard attempt.melody == latest.melody, case .graded(let grade) = attempt.outcome else { return nil }
            return (grade, attempt.id)
        }.first
        var change: Double?
        if case .graded(let grade) = latest.outcome, let earlier {
            change = (grade.inTune - earlier.grade.inTune) * 100
        }
        return SectionComparison(
            section: section, latest: latest.outcome, latestTake: latest.id, previous: earlier?.grade,
            previousTake: earlier?.take, changePoints: change)
    }

    /// The newest outcome of every part, in song order. A part no take covered reads as not sung.
    public func rows() -> [SectionRow] {
        var newest: [Int: (outcome: SectionOutcome, take: UUID, melody: MelodySource)] = [:]
        for take in takes {
            for result in take.results { newest[result.section] = (result.outcome, take.id, result.melody) }
        }
        return sections.map { section in
            let latest = newest[section.id]
            return SectionRow(
                section: section, outcome: latest?.outcome ?? .notSung, take: latest?.take,
                melody: latest?.melody ?? .mix)
        }
    }
}

extension TakeReport {
    /// A report of the newest outcome for every part of the song. Its start and end are the latest take's.
    public init(history: SongHistory, lyricEntries: [LyricEntry]) {
        self.init(
            track: history.track, source: history.source, rows: history.rows(),
            songStart: history.takes.last?.songStart ?? 0, songEnd: history.takes.last?.songEnd ?? 0,
            lyricEntries: lyricEntries, latestKind: history.takes.last?.kind ?? .fullRun(from: 0))
    }
}

extension SongHistory {
    /// More than any song's parts or takes could come to, so a file claiming more is damaged or edited.
    static let maxSections = 6_000
    static let maxLinesPerSection = 2_000
    static let maxTakes = 10_000
    /// The farthest into a song any time can be: a day.
    static let maxSeconds = 86_400.0
    /// The farthest a take's song time can be from a melody's. Lining up never looks past 0.2 s.
    static let maxAlignmentSeconds = 0.5

    /// The history when every number in it can be used safely, else nil. A file that was hand-edited or damaged
    /// can't make a take or a retry compute with a time, an index, or a share that makes no sense. Results for
    /// parts that weren't sung are dropped, since a history never stores them.
    func validated() -> SongHistory? {
        func time(_ value: Double) -> Bool { value.isFinite && value >= 0 && value <= Self.maxSeconds }
        func share(_ value: Double) -> Bool { value.isFinite && value >= 0 && value <= 1 }

        guard version == Self.currentVersion, track.duration.isFinite, !sections.isEmpty,
            sections.count <= Self.maxSections, takes.count <= Self.maxTakes
        else { return nil }
        for (index, section) in sections.enumerated() {
            guard section.id == index, time(section.start), time(section.end), section.start < section.end,
                !section.lines.isEmpty, section.lines.count <= Self.maxLinesPerSection,
                section.lines.allSatisfy({ time($0.start) && time($0.end) && $0.start < $0.end })
            else { return nil }
        }

        var kept = self
        for index in kept.takes.indices {
            var take = kept.takes[index]
            guard time(take.songStart), time(take.songEnd), take.results.count <= sections.count,
                take.alignment.map({ $0.isFinite && abs($0) <= Self.maxAlignmentSeconds }) ?? true
            else { return nil }
            switch take.kind {
            case .fullRun(let start): guard start.isFinite, abs(start) <= Self.maxSeconds else { return nil }
            case .retry(let section): guard sections.indices.contains(section) else { return nil }
            }
            var seen = Set<Int>()
            for result in take.results {
                guard sections.indices.contains(result.section), seen.insert(result.section).inserted else { return nil }
                switch result.outcome {
                case .graded(let grade):
                    guard share(grade.inTune), share(grade.close), share(grade.coverage), grade.medianCents.isFinite,
                        abs(grade.medianCents) <= 600, grade.pairs >= 0
                    else { return nil }
                case .couldntHear(let coverage): guard share(coverage) else { return nil }
                case .noMelody, .notSung: break
                }
            }
            take.results.removeAll { $0.outcome == .notSung }
            kept.takes[index] = take
        }
        return kept
    }
}

/// What looking for a song's history found.
public enum HistoryLoad: Sendable, Equatable {
    /// There is no history, or there was one that couldn't be used and was set aside.
    case missing
    case found(SongHistory)
    /// A history file exists but couldn't be read or set aside, so it must not be replaced.
    case unreadable
}

/// What looking for a song's learned melody found.
public enum MelodyLoad: Sendable, Equatable {
    /// There is no melody, or there was one that couldn't be used and was set aside.
    case missing
    case found(LearnedMelody)
    /// A melody file exists but couldn't be read or set aside, so it must not be replaced.
    case unreadable
}

/// Reads and writes each song's history, the readings of its takes, and its learned melody under
/// `<directory>/<storageID>/`: `history.json`, `takes/<take id>.json`, and `melody.json`. Everything is written
/// atomically.
///
/// A file that can't be trusted never blocks a take: it is too big, it doesn't decode, or a number in it makes no
/// sense. Such a history is renamed `history.corrupt.<date and time>.json`, and such a melody
/// `melody.corrupt.<date and time>.json`. Neither is ever overwritten or deleted, and the song starts a new one. A
/// file that can't be read at all is left alone and reported as unreadable.
/// Nothing here logs a path, a title, or an artist, only that a file was set aside and an error's code.
public struct SongHistoryStore: Sendable {
    /// A history this big has more takes than anyone makes.
    static let maxHistoryBytes = 16 << 20
    /// A take of a four-hour song comes to about 20 MB.
    static let maxTracksBytes = 64 << 20
    static let maxPointsPerLine = 3_000_000
    /// A four-hour melody comes to about 14 MB, and no melody file is bigger than that.
    static let maxMelodyBytes = 32 << 20
    private static let logger = Logger(subsystem: "io.github.childish-sambino.highnote", category: "history")

    public let directory: URL
    private let log: @Sendable (OSLogType, String) -> Void
    /// Called once a history has been read and before `read` returns it, so a test can hold a lookup in flight.
    private let afterRead: (@Sendable () -> Void)?

    /// `log` receives each log line, which never holds a title, an artist, an album, or a path. Without one, the
    /// lines go to the system log.
    public init(directory: URL = LyricsClient.defaultCacheDirectory, log: (@Sendable (OSLogType, String) -> Void)? = nil) {
        self.init(directory: directory, log: log, afterRead: nil)
    }

    init(directory: URL, log: (@Sendable (OSLogType, String) -> Void)?, afterRead: (@Sendable () -> Void)?) {
        self.directory = directory
        self.log = log ?? { level, text in Self.logger.log(level: level, "\(text, privacy: .public)") }
        self.afterRead = afterRead
    }

    /// Writes a line to the store's log, for a caller that has to say what failed.
    func note(_ level: OSLogType, _ text: String) {
        log(level, text)
    }

    /// The song's history, or nil when it has none that can be used.
    public func load(_ track: TrackInfo) -> SongHistory? {
        if case .found(let history) = read(track) { return history }
        return nil
    }

    public func read(_ track: TrackInfo) -> HistoryLoad {
        guard let folder = folder(for: track) else { return .missing }
        let result = loadHistory(in: folder)
        afterRead?()
        return result
    }

    public func save(_ history: SongHistory) throws {
        let folder = try requireFolder(for: history.track)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder().encode(history).write(to: folder.appending(path: "history.json"), options: .atomic)
    }

    /// The song's learned melody. A file that is too big, doesn't decode, or holds numbers that make no sense is set
    /// aside.
    public func readMelody(_ track: TrackInfo) -> MelodyLoad {
        guard let folder = folder(for: track) else { return .missing }
        let file = folder.appending(path: "melody.json")
        guard let size = Self.fileSize(file) else { return .missing }
        guard size <= Self.maxMelodyBytes else {
            return setAside(file, prefix: "melody.corrupt.", noun: "a learned melody", because: "was too big")
                ? .missing : .unreadable
        }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            log(.error, "a learned melody couldn't be read: \(lyricsLogText(for: error))")
            return .unreadable
        }
        guard let melody = try? Self.decoder().decode(LearnedMelody.self, from: data),
            let valid = melody.validated(for: track)
        else {
            return setAside(file, prefix: "melody.corrupt.", noun: "a learned melody", because: "couldn't be used")
                ? .missing : .unreadable
        }
        return .found(valid)
    }

    public func saveMelody(_ melody: LearnedMelody, track: TrackInfo) throws {
        let folder = try requireFolder(for: track)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(melody).write(to: folder.appending(path: "melody.json"), options: .atomic)
    }

    public func saveTracks(_ tracks: TakeTracks, take: UUID, track: TrackInfo) throws {
        let folder = try requireFolder(for: track).appending(path: "takes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder().encode(tracks).write(to: folder.appending(path: "\(take.uuidString).json"), options: .atomic)
    }

    /// A take's readings, or nil when the file is missing, too big, or holds readings that can't be drawn.
    public func loadTracks(take: UUID, track: TrackInfo) -> TakeTracks? {
        guard let folder = folder(for: track) else { return nil }
        let file = folder.appending(path: "takes").appending(path: "\(take.uuidString).json")
        guard let size = Self.fileSize(file) else { return nil }
        guard size <= Self.maxTracksBytes else {
            log(.error, "a take's readings are too big to read")
            return nil
        }
        guard let data = try? Data(contentsOf: file), let tracks = try? Self.decoder().decode(TakeTracks.self, from: data),
            tracks.singer.count <= Self.maxPointsPerLine, tracks.target.count <= Self.maxPointsPerLine,
            tracks.singer.allSatisfy(Self.drawable), tracks.target.allSatisfy(Self.drawable)
        else {
            log(.error, "a take's readings couldn't be read")
            return nil
        }
        return tracks
    }

    /// The history saved most recently, by the time its file was written.
    public func mostRecent() -> SongHistory? {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let dated = folders.compactMap { folder -> (folder: URL, date: Date)? in
            let date = try? folder.appending(path: "history.json").resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            return date.map { (folder, $0) }
        }
        // A few damaged files are set aside as they are met. A directory full of them isn't searched to the end.
        for entry in dated.sorted(by: { $0.date > $1.date }).prefix(20) {
            if case .found(let history) = loadHistory(in: entry.folder) { return history }
        }
        return nil
    }

    private func folder(for track: TrackInfo) -> URL? {
        track.storageFolderName.map { directory.appending(path: $0, directoryHint: .isDirectory) }
    }

    private func requireFolder(for track: TrackInfo) throws -> URL {
        guard let folder = folder(for: track) else { throw CocoaError(.fileWriteInvalidFileName) }
        return folder
    }

    private func loadHistory(in folder: URL) -> HistoryLoad {
        let file = folder.appending(path: "history.json")
        guard let size = Self.fileSize(file) else { return .missing }
        guard size <= Self.maxHistoryBytes else {
            return setAside(file, prefix: "history.corrupt.", noun: "a song history", because: "was too big")
                ? .missing : .unreadable
        }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            log(.error, "a song history couldn't be read: \(lyricsLogText(for: error))")
            return .unreadable
        }
        guard let history = try? Self.decoder().decode(SongHistory.self, from: data),
            let valid = history.validated(), valid.track.storageFolderName == folder.lastPathComponent
        else {
            return setAside(file, prefix: "history.corrupt.", noun: "a song history", because: "couldn't be used")
                ? .missing : .unreadable
        }
        return .found(valid)
    }

    /// Renames a file that can't be used to `<prefix><date and time>.json`, with a counter when that name is taken, so
    /// what might still be worth a look is never overwritten, even by another lookup racing this one. `noun` is what
    /// the log line calls the file. Returns whether the file is out of the way.
    private func setAside(_ file: URL, prefix: String, noun: String, because reason: String) -> Bool {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let base = prefix + stamp.string(from: Date())
        let folder = file.deletingLastPathComponent()
        for attempt in 1...1_000 {
            let name = attempt == 1 ? "\(base).json" : "\(base)-\(attempt).json"
            do {
                try FileManager.default.moveItem(at: file, to: folder.appending(path: name))
                log(.error, "\(noun) \(reason) and was set aside")
                return true
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // Another lookup set it aside first.
                return true
            } catch {
                log(.error, "\(noun) \(reason) and couldn't be set aside: \(lyricsLogText(for: error))")
                return false
            }
        }
        return false
    }

    /// The file's size, or nil when there is no such file.
    private static func fileSize(_ file: URL) -> Int? {
        try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    /// A reading a plot can place: a time near the song and a note in range.
    private static func drawable(_ point: SongPoint) -> Bool {
        point.song.isFinite && point.song >= -1 && point.song <= SongHistory.maxSeconds
            && point.midi.map { $0.isFinite && $0 >= 0 && $0 <= 200 } ?? true
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
