import Foundation
import Testing

@testable import HighnoteCore

@Suite struct McLeodPitchTests {
    @Test(arguments: [48_000.0, 44_100.0])
    func sweepsEverySemitoneFromE2ToC6(rate: Double) {
        let detector = McLeodPitch(sampleRate: rate, windowSize: 2048)
        for note in 40...84 {
            let hz = 440 * pow(2, Double(note - 69) / 12)
            let tone = harmonicTone(frequency: { _ in hz }, seconds: 0.2, rate: rate, harmonics: reciprocalHarmonics(10))
            let estimate = tone[1000..<(1000 + 2048)].withUnsafeBufferPointer { detector.estimate($0) }
            guard let estimate else {
                Issue.record("no estimate for MIDI \(note) at \(rate) Hz")
                continue
            }
            #expect(abs(centsBetween(estimate.hz, hz)) <= 5, "MIDI \(note) at \(rate): \(estimate.hz) Hz vs \(hz) Hz")
            #expect(estimate.clarity >= 0.95, "MIDI \(note) at \(rate): clarity \(estimate.clarity)")
        }
    }

    @Test func weakFundamentalStaysOnTheFundamental() {
        let rate = 48_000.0
        let detector = McLeodPitch(sampleRate: rate, windowSize: 2048)
        let tone = harmonicTone(
            frequency: { _ in 150 }, seconds: 0.2, rate: rate, harmonics: [0.2, 1.0, 0.6, 0.4, 0.3])
        let estimate = tone[1000..<(1000 + 2048)].withUnsafeBufferPointer { detector.estimate($0) }
        #expect(estimate != nil)
        if let estimate { #expect(abs(centsBetween(estimate.hz, 150)) <= 10, "got \(estimate.hz) Hz") }
    }

    @Test func noiseIsNotPitched() {
        let detector = McLeodPitch(sampleRate: 48_000, windowSize: 2048)
        let gate = SingerTracker(sampleRate: 48_000).minimumClarity
        for seed in 1...20 {
            let noise = whiteNoise(count: 2048, std: 0.1, seed: UInt64(seed))
            let estimate = noise.withUnsafeBufferPointer { detector.estimate($0) }
            #expect(estimate == nil || estimate!.clarity < gate, "seed \(seed): \(String(describing: estimate))")
        }
    }
}
