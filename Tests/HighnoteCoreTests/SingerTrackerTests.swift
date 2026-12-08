import Foundation
import Testing

@testable import HighnoteCore

@Suite struct SingerTrackerTests {
    @Test func glideIsStampedAtTheWindowCenter() {
        let rate = 48_000.0
        let glide = harmonicTone(
            frequency: { 200 * pow(2, $0) }, seconds: 1, rate: rate, harmonics: Array(repeating: 0.3, count: 6))
        var tracker = SingerTracker(sampleRate: rate)
        var points: [PitchPoint] = []
        for start in stride(from: 0, to: glide.count, by: 512) {
            let chunk = Array(glide[start..<min(start + 512, glide.count)])
            points += tracker.process(chunk, startTime: 100 + Double(start) / rate)
        }

        let inSpan = points.filter { $0.time >= 100.05 && $0.time <= 100.95 }
        let voiced = inSpan.filter { $0.midi != nil }
        #expect(Double(voiced.count) >= 0.8 * Double(inSpan.count), "\(voiced.count) of \(inSpan.count) voiced")
        for point in voiced {
            let truth = 69 + 12 * log2(200 * pow(2, point.time - 100) / 440)
            let cents = (point.midi! - truth) * 100
            #expect(abs(cents) <= 15, "at \(point.time) the point is \(cents) cents off")
        }
    }

    @Test func onsetShowsWithin35Milliseconds() {
        let rate = 48_000.0
        let silence = [Float](repeating: 0, count: 24_000)
        let tone = harmonicTone(
            frequency: { _ in 220 }, seconds: 0.5, rate: rate, harmonics: Array(repeating: 0.3, count: 6))
        let stream = silence + tone
        var tracker = SingerTracker(sampleRate: rate)
        var points: [PitchPoint] = []
        for start in stride(from: 0, to: stream.count, by: 512) {
            let chunk = Array(stream[start..<min(start + 512, stream.count)])
            points += tracker.process(chunk, startTime: Double(start) / rate)
        }

        // A point's time is its window's center, so the window ended half a window later.
        let windowEnd = { (point: PitchPoint) in point.time * rate + Double(tracker.windowSize / 2) }
        let voiced = points.filter { $0.midi != nil }
        #expect(!voiced.isEmpty)
        #expect(voiced.allSatisfy { windowEnd($0) > 24_000 }, "a voiced point came from audio before the onset")
        if let first = voiced.first {
            #expect(windowEnd(first) <= 24_000 + 1_680, "first voiced window ended at \(windowEnd(first))")
        }
    }

    /// Points from one second of `signal` at 48 kHz, fed in the mic's 512-frame cycles.
    private func track(_ signal: [Float], configure: (inout SingerTracker) -> Void = { _ in }) -> [PitchPoint] {
        var tracker = SingerTracker(sampleRate: 48_000)
        configure(&tracker)
        var points: [PitchPoint] = []
        for start in stride(from: 0, to: signal.count, by: 512) {
            let chunk = Array(signal[start..<min(start + 512, signal.count)])
            points += tracker.process(chunk, startTime: Double(start) / 48_000)
        }
        return points
    }

    private func voicedStretches(_ points: [PitchPoint]) -> Int {
        zip([nil] + points.map(\.midi), points.map(\.midi)).filter { $0 == nil && $1 != nil }.count
    }

    /// Noise that comes up under a held note pulls its clarity below what a new note needs. The note must
    /// carry on as one line instead of dropping out.
    @Test func aHeldNoteCarriesOnWhenNoiseComesUpUnderIt() {
        var signal = harmonicTone(
            frequency: { _ in 220 }, seconds: 1, rate: 48_000, harmonics: Array(repeating: 0.3, count: 6))
        // Most of white noise falls outside the band the tracker keeps, so it takes this much to matter.
        let noise = whiteNoise(count: signal.count, std: 1.2, seed: 11)
        for i in 9_600..<signal.count { signal[i] += noise[i] }

        let points = track(signal).filter { $0.time >= 0.05 && $0.time <= 0.95 }
        let voiced = points.compactMap(\.midi)
        #expect(Double(voiced.count) >= 0.98 * Double(points.count), "\(voiced.count) of \(points.count) voiced")
        #expect(voicedStretches(points) == 1, "\(voicedStretches(points)) stretches")
        #expect(voiced.allSatisfy { abs($0 - 57) < 0.5 })

        // The same signal loses the note when a carrying note gets no lower gate, so the noise is loud enough
        // to test the hold.
        let withoutHold = track(signal) { $0.continuingClarity = $0.minimumClarity }
            .filter { $0.time >= 0.05 && $0.time <= 0.95 }
        #expect(withoutHold.compactMap(\.midi).count < points.count / 2)
    }

    /// A voice that turns creaky mid-note gains a weak tone an octave down, which makes the longer period
    /// look slightly clearer. The line must stay on the note it was holding.
    @Test func aWeakSubharmonicDoesntDropAHeldNoteAnOctave() {
        var signal = harmonicTone(
            frequency: { _ in 220 }, seconds: 1, rate: 48_000, harmonics: Array(repeating: 0.3, count: 6))
        for i in 19_200..<28_800 {
            signal[i] += Float(0.2 * sin(2 * Double.pi * 110 * Double(i) / 48_000))
        }

        let voiced = track(signal).compactMap(\.midi)
        #expect(voiced.count > 150)
        #expect(voiced.allSatisfy { abs($0 - 57) < 0.5 }, "lowest reading \(voiced.min() ?? 0)")

        // Without continuity the same signal reads an octave down, so the subharmonic is strong enough to test it.
        let withoutContinuity = track(signal) { $0.continuitySemitones = 0 }.compactMap(\.midi)
        #expect(withoutContinuity.contains { abs($0 - 45) < 0.5 })
    }
}
