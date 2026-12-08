import Foundation
import Synchronization
import Testing

@testable import HighnoteCore

/// Hands the mix back as the vocal and counts the segments it was asked for.
private final class IdentitySeparator: VocalSeparator {
    private(set) var calls = 0

    func separate(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        vocalsLeft: UnsafeMutableBufferPointer<Float>, vocalsRight: UnsafeMutableBufferPointer<Float>
    ) throws {
        calls += 1
        _ = vocalsLeft.update(fromContentsOf: left)
        _ = vocalsRight.update(fromContentsOf: right)
    }
}

@Suite struct MelodyExtractorTests {
    @Test func identitySeparationRebuildsTheMix() throws {
        let rate = 44_100.0
        let tone = harmonicTone(
            frequency: { 440 * pow(2, (testMelody($0) - 69) / 12) }, seconds: 70, rate: rate,
            harmonics: reciprocalHarmonics(4))
        let noise = whiteNoise(count: tone.count, std: 0.05, seed: 7)
        let separator = IdentitySeparator()

        let result = try #require(
            try MelodyExtractor.separatedStereo(
                left: tone, right: noise, rate: rate, separator: separator, shouldContinue: { true }))

        // 70 s is 12 segments, and the last one is padded.
        #expect(separator.calls == 12)
        #expect(result.left.count == tone.count && result.right.count == noise.count)
        var worst: Float = 0
        for i in 0..<tone.count {
            worst = max(worst, abs(result.left[i] - tone[i]), abs(result.right[i] - noise[i]))
        }
        #expect(worst <= 1e-4, "worst difference \(worst)")
    }

    @Test func silenceSkipsTheModel() throws {
        let silence = [Float](repeating: 0, count: 20 * 44_100)
        let separator = IdentitySeparator()
        let result = try MelodyExtractor.separatedStereo(
            left: silence, right: silence, rate: 44_100, separator: separator, shouldContinue: { true })
        #expect(result == nil)
        #expect(separator.calls == 0)
    }

    @Test func aStopRequestCancelsBetweenSegments() throws {
        let tone = harmonicTone(frequency: { _ in 220 }, seconds: 30, rate: 44_100, harmonics: [1])
        let separator = IdentitySeparator()
        let answers = Mutex(0)
        #expect(throws: CancellationError.self) {
            try MelodyExtractor.separatedStereo(
                left: tone, right: tone, rate: 44_100, separator: separator,
                shouldContinue: { answers.withLock { count in count += 1; return count <= 2 } })
        }
        #expect(separator.calls == 2)
    }

    @Test func aFullExcerptTakesTenModelCalls() throws {
        // 60 s at 44.1 kHz: the tenth segment already reaches the end, so an eleventh would only repeat it.
        let tone = harmonicTone(frequency: { _ in 220 }, seconds: 60, rate: 44_100, harmonics: [1])
        let separator = IdentitySeparator()
        _ = try MelodyExtractor.separatedStereo(
            left: tone, right: tone, rate: 44_100, separator: separator, shouldContinue: { true })
        #expect(separator.calls == 10)
    }

    @Test(arguments: [44_100.0, 48_000.0])
    func samplesThatAreNotNumbersAreSurvived(rate: Double) throws {
        var tone = harmonicTone(frequency: { _ in 220 }, seconds: 20, rate: rate, harmonics: [1, 0.5])
        for i in stride(from: 1000, to: tone.count, by: 7919) { tone[i] = i % 2 == 0 ? .nan : .infinity }
        let result = try #require(
            try MelodyExtractor.separatedStereo(
                left: tone, right: tone, rate: rate, separator: IdentitySeparator(), shouldContinue: { true }))
        #expect(result.left.count == 20 * 44_100 && result.right.count == result.left.count)
        #expect(result.left.allSatisfy { $0.isFinite } && result.right.allSatisfy { $0.isFinite })

        // A model that answers with numbers too big to scale back is just as survivable.
        var loud = tone
        for i in 0..<loud.count { loud[i] *= 10 }
        let overflow = try #require(
            try MelodyExtractor.separatedStereo(
                left: loud, right: loud, rate: rate, separator: HugeSeparator(), shouldContinue: { true }))
        #expect(overflow.left.allSatisfy { $0.isFinite } && overflow.right.allSatisfy { $0.isFinite })
    }

    @Test func aSeparatorThatAnswersWithNumbersThatArentFailsTheExcerpt() throws {
        // Silence stored as learned would never be learned again, so the excerpt throws instead.
        let tone = harmonicTone(frequency: { _ in 220 }, seconds: 70, rate: 44_100, harmonics: [1, 0.5])
        #expect(throws: MelodyExtractorError.nonFiniteOutput) {
            try MelodyExtractor.separatedStereo(
                left: tone, right: tone, rate: 44_100, separator: NaNSeparator(), shouldContinue: { true })
        }
        // One bad sample in the last segment is enough.
        #expect(throws: MelodyExtractorError.nonFiniteOutput) {
            try MelodyExtractor.separatedStereo(
                left: tone, right: tone, rate: 44_100, separator: LateNaNSeparator(), shouldContinue: { true })
        }
    }

    @Test func aRateOrChannelsThatCantBeUsedAreRefused() {
        let tone = [Float](repeating: 0.1, count: 48_000)
        for rate in [0.0, .nan, .infinity, -48_000, 1e12, 999] {
            #expect(throws: MelodyExtractorError.badInput) {
                try MelodyExtractor.separatedStereo(
                    left: tone, right: tone, rate: rate, separator: IdentitySeparator(), shouldContinue: { true })
            }
        }
        #expect(throws: MelodyExtractorError.badInput) {
            try MelodyExtractor.separatedStereo(
                left: tone, right: Array(tone.dropLast()), rate: 48_000, separator: IdentitySeparator(),
                shouldContinue: { true })
        }
    }
}

/// Answers every segment with numbers that aren't.
private final class NaNSeparator: VocalSeparator {
    func separate(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        vocalsLeft: UnsafeMutableBufferPointer<Float>, vocalsRight: UnsafeMutableBufferPointer<Float>
    ) throws {
        for i in 0..<left.count {
            vocalsLeft[i] = i % 3 == 0 ? .nan : .infinity
            vocalsRight[i] = -.infinity
        }
    }
}

/// Answers every segment with the biggest number there is.
private final class HugeSeparator: VocalSeparator {
    func separate(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        vocalsLeft: UnsafeMutableBufferPointer<Float>, vocalsRight: UnsafeMutableBufferPointer<Float>
    ) throws {
        for i in 0..<left.count {
            vocalsLeft[i] = Float.greatestFiniteMagnitude
            vocalsRight[i] = -Float.greatestFiniteMagnitude
        }
    }
}

/// Answers well until the last segment of a 70 s excerpt, whose last vocal sample isn't a number.
private final class LateNaNSeparator: VocalSeparator {
    private var calls = 0

    func separate(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        vocalsLeft: UnsafeMutableBufferPointer<Float>, vocalsRight: UnsafeMutableBufferPointer<Float>
    ) throws {
        calls += 1
        _ = vocalsLeft.update(fromContentsOf: left)
        _ = vocalsRight.update(fromContentsOf: right)
        // 70 s is 12 segments, and the last one is padded to a whole segment, so sample 1,000 is still real audio.
        if calls == 12 { vocalsRight[1_000] = .infinity }
    }
}
