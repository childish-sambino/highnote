import Foundation
import Testing

@testable import HighnoteCore

@Suite struct MelodyNotesTests {
    /// The song's line every 10 ms across `seconds`, with `pitch` giving the reading at each time, nil in a rest.
    private static func line(seconds: Double, _ pitch: (Double) -> Double?) -> [PitchPoint] {
        (0..<Int((seconds / 0.01).rounded())).map { k in
            let time = Double(k) * 0.01
            return PitchPoint(time: time, midi: pitch(time))
        }
    }

    private static func notes(_ pieces: [MelodyPiece]) -> [MelodyPiece] { pieces.filter { $0.pitch != nil } }

    @Test func theRoughPartsNotesAreItsHeldAndNeighborNotes() {
        let rough = roughPart()
        let pieces = MelodyNotes.pieces(rough.targetPoints)
        let notes = Self.notes(pieces)

        #expect(notes.count == rough.notes.count, "\(notes.compactMap(\.pitch))")
        for (note, expected) in zip(notes, rough.notes) {
            #expect(abs((note.pitch ?? 0) - expected) < 0.15, "a note at \(note.pitch ?? 0), expected \(expected)")
        }

        // The stray fragment in the rest is dropped.
        #expect(!pieces.contains { piece in piece.points.contains { rough.fragment.contains($0.time) } })

        // Each slide and scoop between notes is a move.
        for move in rough.moves {
            let middle = (move.lowerBound + move.upperBound) / 2
            let piece = pieces.first { piece in piece.points.contains { abs($0.time - middle) < 0.005 } }
            #expect(piece != nil && piece?.pitch == nil, "the move at \(middle) isn't in a move piece")
        }

        // A note's frames sit inside its bar, which is half a semitone each way.
        var frames = 0
        var inside = 0
        for note in notes {
            let pitch = note.pitch ?? 0
            for point in note.points {
                let off = abs((point.midi ?? 0) - pitch)
                #expect(off <= 1.0, "a note frame \(off) semitones from its note")
                frames += 1
                if off <= 0.5 { inside += 1 }
            }
        }
        #expect(Double(inside) >= 0.95 * Double(frames), "\(inside) of \(frames) note frames inside their bars")
    }

    @Test func aHeldNoteWithWideVibratoIsOneNote() {
        let points = Self.line(seconds: 4) { time in
            (1..<3).contains(time) ? 60 + 0.5 * sin(2 * Double.pi * 5.5 * time) : nil
        }
        let notes = Self.notes(MelodyNotes.pieces(points))
        #expect(notes.count == 1)
        #expect(abs((notes.first?.pitch ?? 0) - 60) < 0.1)
        #expect(Double(notes.first?.points.count ?? 0) >= 0.9 * 200)
    }

    @Test func aWobbleWithinTheBarMergesAndAnExcursionDoesNot() {
        // A second at 60, then the stretch under test, then another second at 60, with no rests.
        func line(from start: Double, to end: Double, _ stretch: @escaping (Double) -> Double) -> [PitchPoint] {
            Self.line(seconds: end + 1) { time in time < start || time >= end ? 60 : stretch(time) }
        }

        // A quarter second a little under, and a quarter second a little over: one note with a wobble in it.
        let wobble = MelodyNotes.pieces(line(from: 1, to: 1.5) { $0 < 1.25 ? 59.7 : 60.3 })
        #expect(Self.notes(wobble).count == 1, "\(wobble.map { [$0.pitch ?? -1, Double($0.points.count)] })")

        // A 0.4 s excursion of four semitones leaves the bar, so the two notes stay two with a move between.
        let excursionLine = line(from: 1, to: 1.4) { 60 + 4 * sin(Double.pi * ($0 - 1) / 0.4) }
        #expect(PitchRuns.band(excursionLine).count == 1, "the excursion and its notes are one stretch of the line")
        let excursion = MelodyNotes.pieces(excursionLine)
        let notes = Self.notes(excursion)
        #expect(notes.count == 2, "\(excursion.map { [$0.pitch ?? -1, Double($0.points.count)] })")
        #expect(notes.allSatisfy { abs(($0.pitch ?? 0) - 60) < 0.1 })
        let peak = excursion.first { piece in piece.points.contains { abs($0.time - 1.2) < 0.005 } }
        #expect(peak?.pitch == nil)
    }

    /// A line of held notes joined by glides, every 10 ms with a rest of a quarter second before and after: each entry is
    /// `(seconds, from, to)`, a hold when `from == to` (with 0.2 semitone of vibrato at 5.5 Hz) and a straight glide
    /// otherwise.
    private static func legato(_ parts: [(seconds: Double, from: Double, to: Double)]) -> [PitchPoint] {
        var points = (0..<25).map { PitchPoint(time: Double($0) * 0.01, midi: nil) }
        for part in parts {
            for k in 0..<Int((part.seconds / 0.01).rounded()) {
                let time = Double(points.count) * 0.01
                let along = Double(k) / (part.seconds / 0.01)
                let vibrato = part.from == part.to ? 0.2 * sin(2 * Double.pi * 5.5 * time) : 0
                points.append(PitchPoint(time: time, midi: part.from + (part.to - part.from) * along + vibrato))
            }
        }
        points += (0..<25).map { PitchPoint(time: Double(points.count + $0) * 0.01, midi: nil) }
        return points
    }

    /// Every note frame sits inside its bar, which is half a semitone each way.
    private static func notesHoldTheirFrames(_ notes: [MelodyPiece]) -> Bool {
        notes.allSatisfy { note in note.points.allSatisfy { abs(($0.midi ?? 0) - (note.pitch ?? 0)) <= 0.5 } }
    }

    @Test func twoNotesJoinedByASlowGlideAreTwoNotes() {
        // A semitone in a quarter second moves 4 semitones a second, which the slope test alone calls steady.
        let notes = Self.notes(MelodyNotes.pieces(Self.legato([(1, 60, 60), (0.25, 60, 61), (1, 61, 61)])))
        #expect(notes.map { ($0.pitch ?? 0).rounded() } == [60, 61], "\(notes.compactMap(\.pitch))")
        #expect(notes.allSatisfy { abs(($0.pitch ?? 0) - ($0.pitch ?? 0).rounded()) < 0.15 })
        #expect(Self.notesHoldTheirFrames(notes))
    }

    @Test func aGlideOfTwoSemitonesInHalfASecondLeavesNoBarInTheMiddle() {
        let line = Self.legato([(1, 60, 60), (0.45, 60, 62), (1, 62, 62)])
        let pieces = MelodyNotes.pieces(line)
        let notes = Self.notes(pieces)
        #expect(notes.map { ($0.pitch ?? 0).rounded() } == [60, 62], "\(notes.compactMap(\.pitch))")
        #expect(Self.notesHoldTheirFrames(notes))
        // The middle of the glide, a semitone from either hold, is a move.
        let middle = line.min { abs(($0.midi ?? 0) - 61) < abs(($1.midi ?? 0) - 61) }?.time ?? 0
        let piece = pieces.first { piece in piece.points.contains { $0.time == middle } }
        #expect(piece != nil && piece?.pitch == nil)
    }

    @Test func aShortNoteBeforeASlowGlideIsStillABar() {
        let notes = Self.notes(MelodyNotes.pieces(Self.legato([(0.5, 60, 60), (0.25, 60, 61), (1.5, 61, 61)])))
        #expect(notes.map { ($0.pitch ?? 0).rounded() } == [60, 61], "\(notes.compactMap(\.pitch))")
        #expect(Self.notesHoldTheirFrames(notes))
    }

    @Test func aNeighborFigureIsThreeNotesAndNotOneBarAtTheStart() {
        let notes = Self.notes(
            MelodyNotes.pieces(Self.legato([(1, 60, 60), (0.25, 60, 61), (0.5, 61, 61), (0.25, 61, 60), (1, 60, 60)])))
        #expect(notes.map { ($0.pitch ?? 0).rounded() } == [60, 61, 60], "\(notes.compactMap(\.pitch))")
        #expect(Self.notesHoldTheirFrames(notes))
    }

    @Test func aQuickScoopAtAStretchsStartIsAMove() {
        // The smoothing reads the stretch's first frames as steady, so only the trim keeps them out of the note.
        let points = Self.line(seconds: 2) { time in
            switch Int((time / 0.01).rounded()) {
            case 50: 61.5
            case 51: 62.2
            case 52: 62.8
            case 53..<153: 63 + 0.2 * sin(2 * Double.pi * 5.5 * time)
            default: nil
            }
        }
        let pieces = MelodyNotes.pieces(points)
        #expect(pieces.count == 2, "\(pieces.map { [$0.pitch ?? -1, Double($0.points.count)] })")
        #expect(pieces.first?.pitch == nil && pieces.first?.points.count == 2)
        #expect(abs((pieces.last?.pitch ?? 0) - 63) < 0.1)
        #expect(pieces.last?.points.first?.midi.map { abs($0 - 62.8) < 0.01 } == true)
    }
}
