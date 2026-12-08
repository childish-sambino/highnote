import Foundation
import Testing

@testable import HighnoteCore

@Suite struct LineAlignerTests {
    /// A melody learned for 60 s from `note`, with `unvoiced` frames given a peak under the threshold.
    private func melody(seconds: Double = 60, unvoiced: (Int) -> Bool = { _ in false }, note: (Double) -> Double)
        -> LearnedMelody
    {
        var result = LearnedMelody(duration: seconds)
        let frames = (0..<Int(seconds * 100)).map { k in
            MelodyFrame(midi: note(Double(k) * 0.01), peak: unvoiced(k) ? 0.1 : 0.8) as MelodyFrame?
        }
        result.merge(frames, firstFrame: 0, keep: [SongSpan(0, seconds)])
        return result
    }

    /// A line at 100 readings a second from 5 s to 55 s whose note at line time s is the song's note at s + lag.
    private func line(lag: Double, note: (Double) -> Double) -> [SongPoint] {
        (500..<5_500).map { k in SongPoint(song: Double(k) * 0.01, midi: note(Double(k) * 0.01 + lag)) }
    }

    @Test(arguments: [0.037, -0.120, 0.0])
    func findsAKnownOffset(lag: Double) throws {
        let found = try #require(
            LineAligner.align(
                line(lag: lag, note: testMelody), to: melody(note: testMelody), threshold: 0.2, from: 5, to: 55,
                minimumFrames: 300))
        #expect(abs(found.lag - lag) <= 0.001, "found \(found.lag)")
        #expect(found.frames >= 4_900 && found.margin >= LineAligner.minimumMargin)
    }

    @Test func ignoresMixNoise() throws {
        let lag = 0.052
        var generator = SeededGenerator(seed: 3)
        // The melody is unvoiced for every fifth stretch of 0.5 s, where the mix still has other instruments.
        let stored = melody(unvoiced: { ($0 / 50) % 5 == 4 }, note: testMelody)
        var noisy: [SongPoint] = []
        for point in line(lag: lag, note: testMelody) {
            let stretch = Int((point.song + lag) * 100) / 50
            if stretch % 5 == 4 {
                // A voiced reading at a random note, where the stored frame is unvoiced.
                if Double.random(in: 0..<1, using: &generator) < 0.25 {
                    noisy.append(SongPoint(song: point.song, midi: Double.random(in: 40...80, using: &generator)))
                }
                continue
            }
            // One in ten is an octave away, as with a bass or a harmony.
            let octave = Double.random(in: 0..<1, using: &generator) < 0.10
            noisy.append(SongPoint(song: point.song, midi: (point.midi ?? 0) + (octave ? 12 : 0)))
        }
        let found = try #require(
            LineAligner.align(noisy, to: stored, threshold: 0.2, from: 5, to: 55, minimumFrames: 300))
        #expect(abs(found.lag - lag) <= 0.002, "found \(found.lag)")
    }

    @Test func refusesAmbiguousAndOutOfRangeLines() {
        // One held note fits every lag.
        let held: (Double) -> Double = { _ in 60 }
        #expect(
            LineAligner.align(
                line(lag: 0.03, note: held), to: melody(note: held), threshold: 0.2, from: 5, to: 55, minimumFrames: 300)
                == nil)

        // A trill between two notes a whole step apart every 80 ms fits lags 160 ms apart equally.
        let trill: (Double) -> Double = { Int(($0 * 1000).rounded(.down)) / 80 % 2 == 0 ? 60 : 62 }
        #expect(
            LineAligner.align(
                line(lag: 0.0, note: trill), to: melody(note: trill), threshold: 0.2, from: 5, to: 55, minimumFrames: 300)
                == nil)

        // A true offset of a quarter second is beyond the search.
        #expect(
            LineAligner.align(
                line(lag: 0.25, note: testMelody), to: melody(note: testMelody), threshold: 0.2, from: 5, to: 55,
                minimumFrames: 300) == nil)

        // Too few readings to trust.
        let short = Array(line(lag: 0.03, note: testMelody).prefix(100))
        #expect(
            LineAligner.align(short, to: melody(note: testMelody), threshold: 0.2, from: 5, to: 55, minimumFrames: 300)
                == nil)
    }

    @Test func aLineWithNothingLearnedUnderItHasNoAlignment() {
        let empty = LearnedMelody(duration: 60)
        #expect(
            LineAligner.align(
                line(lag: 0, note: testMelody), to: empty, threshold: 0.2, from: 5, to: 55, minimumFrames: 300) == nil)
    }

    /// A 300 s song voiced about 55% of the time, in runs of 0.2 to 2 s on one random note each with a little vibrato.
    private func randomSong(_ generator: inout SeededGenerator) -> [MelodyFrame?] {
        var frames = [MelodyFrame?](repeating: nil, count: 30_000)
        var k = 0
        while k < frames.count {
            let voiced = Double.random(in: 0..<1, using: &generator) < 0.55
            let note = Double(Int.random(in: 55...75, using: &generator))
            let length = Int.random(in: 20...200, using: &generator)
            for i in 0..<length where voiced && k + i < frames.count {
                frames[k + i] = MelodyFrame(midi: note + 0.15 * sin(2 * Double.pi * 5.5 * Double(i) * 0.01), peak: 0.8)
            }
            k += length
        }
        return frames
    }

    /// How many of 40 finishing listens line their own line up with what was learned before, and how many of those
    /// lags are wrong. A listen's window is `window(gap)`, and the gap itself has nothing learned to line up with.
    private func trials(window: (SongSpan) -> (start: Double, stop: Double)) -> (accepted: Int, wrong: Int) {
        var generator = SeededGenerator(seed: 21)
        let frames = randomSong(&generator)
        var accepted = 0
        var wrong = 0
        for _ in 0..<40 {
            let gapStart = (Double.random(in: 40...230, using: &generator) * 100).rounded() / 100
            let gap = SongSpan(gapStart, gapStart + Double.random(in: 10...40, using: &generator))
            var partial = LearnedMelody(duration: 300)
            partial.merge(frames, firstFrame: 0, keep: SongSpans.subtract([SongSpan(0, 299)], [gap]))
            // The run's song time is `lag` behind the stored song's.
            // A whole number of frames, since the stand-in line is read off the same 10 ms grid.
            let lag = Double(Int.random(in: -15...15, using: &generator)) * 0.01
            let listen = window(gap)
            var line: [SongPoint] = []
            for index in Int((listen.start + 1.5) * 100)..<Int(listen.stop * 100) {
                let song = Double(index) * 0.01
                if let frame = frames[Int(((song + lag) * 100).rounded())] {
                    // One reading in ten is an octave away, as with a bass or a harmony.
                    let octave = Double.random(in: 0..<1, using: &generator) < 0.10
                    line.append(SongPoint(song: song, midi: frame.midi + (octave ? 12 : 0)))
                } else if Double.random(in: 0..<1, using: &generator) < 0.25 {
                    // The mix has other instruments where the vocal is silent.
                    line.append(SongPoint(song: song, midi: Double.random(in: 40...80, using: &generator)))
                }
            }
            if let found = LineAligner.align(
                line, to: partial, threshold: 0.2, from: listen.start + 1.5, to: listen.stop, minimumFrames: 300)
            {
                accepted += 1
                if abs(found.lag - lag) > 0.002 { wrong += 1 }
            }
        }
        return (accepted, wrong)
    }

    @MainActor
    @Test func aTwelveSecondRunUpGivesEnoughOverlapToLineUpWithoutMistakes() {
        let long = trials { TakeController.listenWindow($0, duration: 300) }
        // The earlier window: 5 s before the gap and 1 s after it.
        let short = trials { (max(0, $0.start - 5), min($0.end + 1, 299.7)) }
        print("line-up acceptance of 40 finishing listens: \(long.accepted) with a 12 s run-up, \(short.accepted) with 5 s")
        #expect(long.accepted >= 36 && long.wrong == 0, "\(long)")
        #expect(short.accepted < 20 && short.wrong == 0, "\(short)")
    }
}
