import Foundation
import Testing

@testable import HighnoteCore

@Suite struct PitchRunsTests {
    /// A singer on the song's line for 215 s, with `glitches` slips of one or two readings at -19, -24, or +12
    /// semitones, a third of them in the song's rest, where there is no note to pull the octave shift around.
    private static func singerWithGlitches(_ glitches: Int, seed: UInt64) -> (points: [PitchPoint], slipped: Set<Int>) {
        var random = SeededRandom(seed: seed)
        let count = Int(215 / readingStep)
        var points = (0..<count).map { k -> PitchPoint in
            let time = Double(k) * readingStep
            return PitchPoint(time: time, midi: (wholeSongMelody(time) ?? testMelody(time)) + 0.2 * sin(time * 5))
        }
        var slipped: Set<Int> = []
        let slips = [-19.0, -24, 12]
        for g in 0..<glitches {
            let start = g % 3 == 0 ? Int((121 + 8 * random.unit()) / readingStep) : Int(random.unit() * Double(count - 20))
            // Keep the slips apart, so each is its own piece between two jumps.
            guard !(start - 3...start + 3).contains(where: slipped.contains) else { continue }
            for j in 0..<(1 + g % 2) {
                points[start + j].midi = points[start + j].midi.map { $0 + slips[g % 3] }
                slipped.insert(start + j)
            }
        }
        return (points, slipped)
    }

    private static func index(of point: PitchPoint, in points: [PitchPoint]) -> Int {
        var low = 0
        var high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].time < point.time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func isJump(_ a: PitchPoint, _ b: PitchPoint) -> Bool {
        guard let x = a.midi, let y = b.midi else { return false }
        return abs(b.time - a.time) <= PitchRuns.gapSeconds && abs(y - x) >= PitchRuns.jumpSemitones
    }

    @Test func glitchesNeverDrawAsSpikes() {
        let (singer, slipped) = Self.singerWithGlitches(60, seed: 3)
        #expect(slipped.count > 70)
        let line = VoicedLine(wholeSongTarget())
        let shifts = BandTrace.shifts(singer, matches: BandTrace.matches(singer, target: line))
        let runs = PitchRuns.singer(singer, shifts: shifts)
        #expect(runs.count > 40)

        var drawnSlips = 0
        for run in runs {
            let first = Self.index(of: run[0], in: singer)
            let last = first + run.count - 1
            // Every reading of a run is the next raw reading, and no two neighbors in it are a jump apart.
            for k in 0..<run.count {
                #expect(singer[first + k].time == run[k].time)
                if k > 0 { #expect(!Self.isJump(singer[first + k - 1], singer[first + k])) }
                if slipped.contains(first + k) { drawnSlips += 1 }
            }
            let bordersAJump =
                (first > 0 && Self.isJump(singer[first - 1], singer[first]))
                || (last + 1 < singer.count && Self.isJump(singer[last], singer[last + 1]))
            if bordersAJump { #expect(run.count >= PitchRuns.glitchReadings, "a \(run.count)-reading piece beside a jump") }
        }
        #expect(drawnSlips == 0)
    }

    @Test func aGlideStaysOnePieceAndAShiftChangeSplitsIt() {
        // Eight readings 5.3 ms apart climb 7 semitones in 40 ms, with nothing like a jump between neighbors.
        let glide = (0..<8).map { PitchPoint(time: 1 + Double($0) * readingStep, midi: 60 + Double($0)) }
        let runs = PitchRuns.singer(glide, shifts: [Double?](repeating: 0, count: 8))
        #expect(runs.count == 1 && runs[0].count == 8)

        var shifts = [Double?](repeating: 0, count: 8)
        for k in 4..<8 { shifts[k] = 12 }
        let split = PitchRuns.singer(glide, shifts: shifts)
        #expect(split.map(\.count) == [4, 4])
        #expect(split[1][0].midi == 76.0)
    }

    @Test func bandStepsAtNoteChangesAndFollowsSlides() {
        let runs = PitchRuns.band(wholeSongTarget())
        #expect(runs.count > 400)
        for run in runs {
            for (a, b) in zip(run, run.dropFirst()) {
                #expect(b.time - a.time <= PitchRuns.gapSeconds)
                #expect(abs(b.midi! - a.midi!) <= PitchRuns.bandStepSemitones)
            }
        }
        // The 120 s to 130 s rest has no band in it.
        #expect(!runs.contains { run in run.contains { $0.time > 120.02 && $0.time < 129.98 } })

        // A 4-semitone slide over 100 ms is 0.4 a frame, so it draws as one slope.
        let slide = (0...10).map { PitchPoint(time: 5 + Double($0) * 0.01, midi: 60 + Double($0) * 0.4) }
        #expect(PitchRuns.band(slide).count == 1)
    }
}
