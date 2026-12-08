import Foundation
import Testing

@testable import HighnoteCore

@Suite struct TapResamplerTests {
    @Test func convertAllKeepsTheLengthAndTheTimeOfEverySample() throws {
        let seconds = 3.0
        let tone = harmonicTone(frequency: { _ in 1000 }, seconds: seconds, rate: 48_000, harmonics: [0.5])
        let resampler = try #require(TapResampler(inputRate: 48_000))

        let converted = resampler.convertAll(tone)

        // The same stretch of time, with the first sample where the first input sample was.
        #expect(converted.count == 48_000)
        var worst: Float = 0
        for i in 1000..<(converted.count - 1000) {
            // `harmonicTone` advances its phase before it reads it, so input sample n holds the value at (n + 1) / rate.
            let expected = Float(0.5 * sin(2 * Double.pi * 1000 * (Double(i) / 16_000 + 1 / 48_000)))
            worst = max(worst, abs(converted[i] - expected))
        }
        #expect(worst < 0.01, "worst difference \(worst)")
    }

    @Test func samplesThatAreNotNumbersBecomeSilenceInsteadOfSpreading() throws {
        var tone = harmonicTone(frequency: { _ in 1000 }, seconds: 1, rate: 48_000, harmonics: [0.5])
        tone[20_000] = .nan
        tone[30_000] = .infinity
        let converted = try #require(TapResampler(inputRate: 48_000)).convertAll(tone)
        #expect(converted.count == 16_000)
        #expect(converted.allSatisfy { $0.isFinite })
    }

    @Test func ratesThatCantBeUsedMakeNoResampler() {
        for rate in [0.0, .nan, .infinity, -48_000, 1e12, 999] {
            #expect(TapResampler(inputRate: rate) == nil)
            #expect(TapResampler(inputRate: 48_000, outputRate: rate) == nil)
        }
    }
}
