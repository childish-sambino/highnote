import Foundation

@testable import HighnoteCore

/// A song of 215 s: `testMelody` with each note's first 3 s of every 16 lifted an octave, and a 10 s rest from 120 s
/// to 130 s.
func wholeSongMelody(_ song: Double) -> Double? {
    guard song >= 0, song < 215, !(120..<130).contains(song) else { return nil }
    let lift = song.truncatingRemainder(dividingBy: 16) < 3 ? 12.0 : 0.0
    return testMelody(song) + lift
}

/// The song's line as the tap hears it, every 10 ms across `from..<to`, nil in the rest.
func wholeSongTarget(from: Double = 0, to: Double = 215) -> [PitchPoint] {
    let first = Int((from / 0.01).rounded(.up))
    let last = Int((to / 0.01).rounded(.down))
    return (first..<last).map { PitchPoint(time: Double($0) * 0.01, midi: wholeSongMelody(Double($0) * 0.01)) }
}

/// Readings at the mic's rate, 187.5 a second.
let readingStep = 1 / 187.5

/// A seeded xorshift generator, so a test's singing never changes.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    }

    mutating func unit() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state >> 11) / Double(1 << 53)
    }
}

/// An 18 s part that is hard on the plot, placed at 2 s: a melody that scoops into its phrases, slides between its
/// notes, and leaves a stray fragment of 5 frames in a rest, with a singer who slips on purpose in five places and
/// scoops into a note from 7 semitones under after a rest. Every
/// number is generated, from the same event list as the screens' `report-rough-take`.
struct RoughPart {
    /// The part, 2 to 20 s, with one lyric line.
    var section: SongSection
    /// The melody's readings every 10 ms from 1 s.
    var target: [SongPoint]
    /// The singer's readings, 187.5 a second, from 1.5 s for 19 s.
    var singer: [SongPoint]
    /// The 14 held pitches in order.
    var notes: [Double]
    /// Each note's span in song time, in the same order.
    var notesTimes: [ClosedRange<Double>]
    /// The span of each slide or scoop between notes.
    var moves: [ClosedRange<Double>]
    /// The stray fragment of the melody in a rest.
    var fragment: ClosedRange<Double>
    /// A slip of the pitch detector, 19.02 semitones under the voice, preceded by 8 ms of unvoiced readings.
    var slip: ClosedRange<Double>
    /// A slip of an octave under.
    var octaveSlip: ClosedRange<Double>
    /// A real wrong note, 3 semitones high.
    var wrongNote: ClosedRange<Double>
    /// A stretch sung 10 semitones under, which the octave fold draws 2 over.
    var offByATone: ClosedRange<Double>
    /// A dip a tenth of a second long to 7 semitones under the song, which the octave fold alone draws 5 over it.
    var dip: ClosedRange<Double>
    /// A scoop up from 7 semitones under the song, in the first tenth of a second of the stretch after the rest, which
    /// the octave fold alone draws an octave up until the singer is in tune.
    var scoop: ClosedRange<Double>

    var targetPoints: [PitchPoint] { target.map { PitchPoint(time: $0.song, midi: $0.midi) } }
    var singerPoints: [PitchPoint] { singer.map { PitchPoint(time: $0.song, midi: $0.midi) } }
}

func roughPart() -> RoughPart {
    let offset = 2.0
    // (start, end, from, to) in seconds from the part's start. A note has the same `from` and `to`.
    let notes: [(Double, Double, Double)] = [
        (0.1, 1.0, 67), (1.12, 2.6, 63), (2.66, 2.86, 65), (2.92, 4.9, 63), (5.7, 7.0, 58), (7.08, 7.3, 60),
        (7.38, 9.2, 58), (9.5, 10.4, 53), (11.1, 11.8, 67), (11.92, 13.2, 63), (13.26, 14.0, 62), (14.3, 16.6, 63),
        (16.7, 17.0, 65), (17.1, 17.9, 63),
    ]
    let moves: [(Double, Double, Double, Double)] = [
        (0.0, 0.1, 64.5, 67), (1.0, 1.12, 67, 63), (2.6, 2.66, 63, 65), (2.86, 2.92, 65, 63), (5.6, 5.7, 55.5, 58),
        (7.0, 7.08, 58, 60), (7.3, 7.38, 60, 58), (9.2, 9.5, 58, 53), (11.0, 11.1, 64.5, 67), (11.8, 11.92, 67, 63),
        (13.2, 13.26, 63, 62), (16.6, 16.7, 63, 65), (17.0, 17.1, 65, 63),
    ]
    let fragmentAt = (5.25, 5.30, 56.5)
    func melody(_ song: Double) -> Double? {
        let at = song - offset
        if (fragmentAt.0..<fragmentAt.1).contains(at) { return fragmentAt.2 }
        if let note = notes.first(where: { $0.0 <= at && at < $0.1 }) {
            return note.2 + (note.1 - note.0 >= 0.6 ? 0.2 * sin(2 * Double.pi * 5.5 * song) : 0)
        }
        if let move = moves.first(where: { $0.0 <= at && at < $0.1 }) {
            return move.2 + (move.3 - move.2) * (at - move.0) / (move.1 - move.0)
        }
        return nil
    }

    let target = (0..<2_000).map { k -> SongPoint in
        let song = 1.0 + Double(k) * 0.01
        return SongPoint(song: song, midi: melody(song))
    }

    let step = readingStep
    let glide = 1 - exp(-step / 0.025)
    var sung: Double?
    var singer: [SongPoint] = []
    for k in 0..<Int(19 / step) {
        let song = 1.5 + Double(k) * step
        let at = song - offset
        guard let line = melody(song), !(5.2..<5.35).contains(at) else {
            singer.append(SongPoint(song: song, midi: nil))
            sung = nil
            continue
        }
        let scoopUnder: Double = (5.6..<5.7).contains(at) ? 6.7 * (1 - (at - 5.6) / 0.1) : 0
        let goal = line - 0.33 + 0.3 * sin(2 * Double.pi * 6 * song) + ((12.4..<12.6).contains(at) ? 3 : 0) - ((2.0..<2.1).contains(at) ? 7 : 0)
            - scoopUnder
        let here = sung.map { $0 + (goal - $0) * glide } ?? goal
        sung = here
        var midi: Double? = here
        if (14.8..<16.05).contains(at) { midi? -= 10 }
        if (7.8..<8.1).contains(at) { midi? -= 12 }
        if (3.40..<3.55).contains(at) { midi? -= 19.02 }
        if (3.392..<3.40).contains(at) { midi = nil }
        singer.append(SongPoint(song: song, midi: midi))
    }

    func span(_ start: Double, _ end: Double) -> ClosedRange<Double> { (offset + start)...(offset + end) }
    return RoughPart(
        section: SongSection(id: 0, start: 2, end: 20, lines: [LineWindow(start: 2, end: 20)]), target: target,
        singer: singer, notes: notes.map(\.2), notesTimes: notes.map { span($0.0, $0.1) },
        moves: moves.map { span($0.0, $0.1) }, fragment: span(fragmentAt.0, fragmentAt.1), slip: span(3.40, 3.55),
        octaveSlip: span(7.8, 8.1), wrongNote: span(12.4, 12.6), offByATone: span(14.8, 16.05), dip: span(2.0, 2.1),
        scoop: span(5.6, 5.7))
}
