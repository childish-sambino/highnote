import Foundation
import Testing

@testable import HighnoteCore

@Suite struct BandTraceTests {
    /// 215 s of singing an octave under the song, in tune for three readings in four and 3 semitones off for the rest,
    /// in stretches of a fifth of a second, with a reading in 20 unvoiced.
    private static let singer: [PitchPoint] = {
        var random = SeededRandom(seed: 5)
        var off = false
        return (0..<Int(215 / readingStep)).map { k in
            let time = Double(k) * readingStep
            if k % 37 == 0 { off = random.unit() < 0.25 }
            guard random.unit() >= 0.05, let note = wholeSongMelody(time) else { return PitchPoint(time: time, midi: nil) }
            return PitchPoint(time: time, midi: note - 12 + (off ? 3 : 0.2 * sin(time * 4)))
        }
    }()

    private static let target = wholeSongTarget()

    /// The song readings that some reading matched inside the grader's limit, by the grader's own matcher and fold, at
    /// or before `through`.
    private static func expectedHits(through: Double) -> Set<Double> {
        let line = VoicedLine(target)
        var hits: Set<Double> = []
        for reading in singer {
            guard let midi = reading.midi, let index = line.nearest(to: reading.time),
                abs(TakeScorer.fold((midi - line.midis[index]) * 100)) <= TakeScorer.inTuneCents,
                line.times[index] <= through
            else { continue }
            hits.insert(line.times[index])
        }
        return hits
    }

    private static func hitTimes(through: Double) -> Set<Double> {
        let trace = BandTrace.make(singer: singer, target: target, visible: 0...215, hitsThrough: through)
        return Set(trace.hits.flatMap { $0.points.map(\.time) })
    }

    @Test func onlyInsideMatchesMarkHitsAndNothingPastThePlayheadIsMarked() {
        // Nothing but inside matches mark a song reading, and every such match does. A quarter of the singing is
        // 3 semitones off, so the hits are neither everything nor nothing.
        let all = Self.hitTimes(through: 215)
        let wrongAll = all.symmetricDifference(Self.expectedHits(through: 215)).count
        #expect(wrongAll == 0, "song readings marked or missed against the grader")
        let voiced = VoicedLine(Self.target).count
        #expect(all.count > voiced / 2 && all.count < voiced * 9 / 10)

        // Nothing past the playhead is marked, though singing there matched inside.
        let past = Self.hitTimes(through: 100)
        let wrongPast = past.symmetricDifference(Self.expectedHits(through: 100)).count
        #expect(wrongPast == 0, "song readings marked or missed up to the playhead")
        #expect(past.filter { $0 > 100 }.count == 0, "song readings marked after the playhead")
        #expect(past.contains { $0 > 99 })
        #expect(all.contains { $0 > 100 })
    }

    @Test func theRibbonIsExactlyOneSemitoneTallWhereverTheMelodySlopes() {
        // A slide of 8 semitones in 100 ms, then a held note with vibrato: slopes of every steepness.
        let slide = (0...10).map { PitchPoint(time: 5 + Double($0) * 0.01, midi: 60 + Double($0) * 0.4) }
        let held = (0..<120).map { PitchPoint(time: 6 + Double($0) * 0.01, midi: 64 + 0.3 * sin(Double($0) * 0.35)) }
        for run in [slide, held] {
            var corners: [(time: Double, midi: Double)] = []
            BandRibbon.vertices(run, extend: TakeScorer.matchWindow) { corners.append((time: $0, midi: $1)) }
            // Two corners for each reading, and four more for the ends.
            #expect(corners.count == 2 * run.count + 4)
            let edge = corners.count / 2
            #expect(corners[0].time == run[0].time - TakeScorer.matchWindow)
            #expect(corners[edge - 1].time == run[run.count - 1].time + TakeScorer.matchWindow)
            for k in 0..<edge {
                let upper = corners[k]
                let lower = corners[corners.count - 1 - k]
                #expect(upper.time == lower.time)
                #expect(abs(upper.midi - lower.midi - 2 * TakeScorer.inTuneCents / 100) < 1e-9)
            }
        }
    }

    @Test func aHitReachesAsFarAsTheBandOnlyWhereTheBandEndsToo() {
        // Two held notes of 1 s each, 5 s apart. The singer is inside for the middle of the first, from 1.3 s to 1.7 s,
        // and for the whole of the second, and a third of a second off pitch in between.
        func held(_ from: Double, _ to: Double, _ midi: Double) -> [PitchPoint] {
            (Int((from / 0.01).rounded())..<Int((to / 0.01).rounded())).map { PitchPoint(time: Double($0) * 0.01, midi: midi) }
        }
        let target = held(1, 2, 60) + held(7, 8, 64)
        let singer = (held(1, 1.3, 63) + held(1.3, 1.7, 60) + held(1.7, 2, 63) + held(7, 8, 64)).map {
            PitchPoint(time: $0.time, midi: $0.midi)
        }
        let trace = BandTrace.make(singer: singer, target: target, visible: 0...10, hitsThrough: 10)
        #expect(trace.hits.count == 2)

        let middle = trace.hits[0]
        #expect(abs(middle.points[0].time - 1.3) < 1e-9 && abs(middle.points[middle.points.count - 1].time - 1.69) < 1e-9)
        #expect(middle.before == HitRun.halfFrame && middle.after == HitRun.halfFrame)

        // The whole second note starts and ends where its band does, so its hit reaches as far as the band.
        let whole = trace.hits[1]
        #expect(whole.before == TakeScorer.matchWindow && whole.after == TakeScorer.matchWindow)

        // A hit that starts with its band but stops short of the band's end reaches the full distance only at the start.
        let late = BandTrace.make(
            singer: held(1, 1.4, 60) + held(1.4, 2, 63), target: held(1, 2, 60), visible: 0...10, hitsThrough: 10)
        #expect(late.hits.count == 1)
        #expect(late.hits[0].before == TakeScorer.matchWindow && late.hits[0].after == HitRun.halfFrame)
    }
}
