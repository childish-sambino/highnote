import Foundation

/// Grades saved takes again against a song's learned melody, for the parts the melody has since come to cover.
/// A take that was graded against the live line on the mix is graded again against the melody, so its results
/// compare with the ones that follow. Everything here is pure: the caller loads the readings and saves the result.
public enum Regrade {
    /// One part's result in one take.
    public struct Key: Hashable, Sendable {
        public var take: UUID
        public var section: Int

        public init(take: UUID, section: Int) {
            self.take = take
            self.section = section
        }
    }

    /// The longest stretch of a take's own line that is lined up with the melody.
    public static let alignWindowSeconds = 90.0
    /// How many of the line's readings a lag has to be scored on.
    public static let minimumFrames = 300

    /// The parts of each take whose result was graded against the mix and that the melody covers now, by take.
    /// `skipping` holds results that were tried and couldn't be regraded, so they aren't tried again.
    public static func pending(_ history: SongHistory, melody: LearnedMelody, skipping: Set<Key> = []) -> [UUID: [Int]] {
        var covered = Set<Int>()
        for section in history.sections where melody.covers(SongSpan(section.start, section.end)) {
            covered.insert(section.id)
        }
        var found: [UUID: [Int]] = [:]
        for take in history.takes {
            let ids = take.results.filter {
                $0.melody == .mix && covered.contains($0.section) && !skipping.contains(Key(take: take.id, section: $0.section))
            }.map(\.section)
            if !ids.isEmpty { found[take.id] = ids }
        }
        return found
    }

    /// Lines a take's own line up with the melody. The window starts 1.5 s after where the take landed and runs for at
    /// most `alignWindowSeconds` or to the end of the line. Also how many readings the search had to go on.
    public static func alignment(
        of line: [SongPoint], landed: Double, to melody: LearnedMelody, threshold: Double
    ) -> (alignment: Alignment?, readings: Int) {
        let from = landed + 1.5
        guard let last = line.last?.song, last > from else { return (nil, 0) }
        let to = min(last, from + alignWindowSeconds)
        let readings = line.filter { $0.midi != nil && $0.song >= from && $0.song < to }.count
        let found = LineAligner.align(line, to: melody, threshold: threshold, from: from, to: to, minimumFrames: minimumFrames)
        return (found, readings)
    }

    /// The take with the results of `ids` graded again against the melody. A result that comes out not sung stays as
    /// it was, and so does one for a part that isn't in `sections`.
    ///
    /// The take's own alignment is kept when it has one, so every result of a take is graded at one shift. A take
    /// with none whose results were all graded against the mix is lined up from its readings, and one that already
    /// has results graded against the melody was graded on the song's clock, so it stays on it.
    public static func regrade(
        _ take: TakeSummary, sections: [SongSection], ids: [Int], tracks: TakeTracks, melody: LearnedMelody,
        threshold: Double
    ) -> TakeSummary {
        var updated = take
        var lag = take.alignment
        if lag == nil, !take.results.contains(where: { $0.melody == .learned }) {
            lag = alignment(of: tracks.target, landed: take.songStart, to: melody, threshold: threshold).alignment?.lag
        }
        var changed = false
        for index in updated.results.indices {
            let result = updated.results[index]
            guard result.melody == .mix, ids.contains(result.section),
                let section = sections.first(where: { $0.id == result.section })
            else { continue }
            let outcome = TakeScorer.outcome(
                section, singer: tracks.singer, songStart: take.songStart, songEnd: take.songEnd, melody: melody,
                alignment: lag ?? 0, threshold: threshold)
            if outcome == .notSung { continue }
            updated.results[index] = SectionResult(section: result.section, outcome: outcome, melody: .learned)
            changed = true
        }
        if changed { updated.alignment = lag }
        return updated
    }

    /// Puts the regraded results into `history` as it stands now, which may have takes the regrade never saw. Only a
    /// result that is still graded against the mix is replaced, and every other take and result is left as it is.
    /// Returns the parts whose results changed.
    public static func merge(_ regraded: [TakeSummary], into history: SongHistory) -> (history: SongHistory, changed: Set<Int>) {
        var current = history
        var changed: Set<Int> = []
        for take in regraded {
            guard let index = current.takes.firstIndex(where: { $0.id == take.id }) else { continue }
            var merged = current.takes[index]
            var touched = false
            for result in take.results where result.melody == .learned {
                guard let slot = merged.results.firstIndex(where: { $0.section == result.section && $0.melody == .mix })
                else { continue }
                merged.results[slot] = result
                changed.insert(result.section)
                touched = true
            }
            if touched, merged.alignment == nil { merged.alignment = take.alignment }
            current.takes[index] = merged
        }
        return (current, changed)
    }
}
