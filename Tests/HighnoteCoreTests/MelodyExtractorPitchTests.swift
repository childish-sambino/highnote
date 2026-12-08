import Foundation
import Testing

@testable import HighnoteCore

/// A perfect separator for a mix whose channels are voice + instrument and voice - instrument.
private final class MidSeparator: VocalSeparator {
    func separate(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        vocalsLeft: UnsafeMutableBufferPointer<Float>, vocalsRight: UnsafeMutableBufferPointer<Float>
    ) throws {
        for i in 0..<left.count {
            let mid = (left[i] + right[i]) / 2
            vocalsLeft[i] = mid
            vocalsRight[i] = mid
        }
    }
}

@Suite(.enabled(if: FileManager.default.fileExists(atPath: RMVPEModel.installedURL.path)))
struct MelodyExtractorPitchTests {
    private static func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

    /// Cents folded to -600..<600, so an octave error costs nothing.
    private static func fold(_ cents: Double) -> Double {
        let wrapped = (cents + 600).truncatingRemainder(dividingBy: 1200)
        return (wrapped < 0 ? wrapped + 1200 : wrapped) - 600
    }

    @Test func aSungLineComesThroughOnTheGridAtFortyEightKilohertz() throws {
        let rate = 48_000.0
        let seconds = 70.0
        // Scaled so the mix stays inside the capture's 16-bit range.
        let voice = harmonicTone(
            frequency: { Self.hz(testMelody($0)) }, seconds: seconds, rate: rate, harmonics: reciprocalHarmonics(8)
        ).map { $0 * 0.05 }
        let voiceLevel = (voice.reduce(0) { $0 + Double($1 * $1) } / Double(voice.count)).squareRoot()
        // A sawtooth at 110 Hz, twice as loud as the voice.
        let sawLevel = 2 * voiceLevel * 3.0.squareRoot()
        let instrument = (0..<voice.count).map { i -> Float in
            let phase = (Double(i) * 110 / rate).truncatingRemainder(dividingBy: 1)
            return Float((2 * phase - 1) * sawLevel)
        }

        // The capture holds the mix as the tap would deliver it, in 512-frame chunks.
        let capture = try #require(TapCapture(sampleRate: rate, maxSeconds: 80))
        capture.arm(fromHost: 0)
        var chunk = [Float](repeating: 0, count: 1024)
        for start in stride(from: 0, to: voice.count, by: 512) {
            let count = min(512, voice.count - start)
            for i in 0..<count {
                chunk[2 * i] = voice[start + i] + instrument[start + i]
                chunk[2 * i + 1] = voice[start + i] - instrument[start + i]
            }
            chunk.withUnsafeBufferPointer {
                capture.appendStereo($0, frames: count, hostTime: Double(start) / rate, restarted: false)
            }
        }

        let extractor = MelodyExtractor(separator: MidSeparator(), pitch: try RMVPEModel())
        let usable = SongSpan(0, Double(capture.frameCount) / rate)
        let clock = SongClock(anchorTapHost: 0, anchorSong: 0)
        var line = [MelodyFrame?](repeating: nil, count: Int((usable.end * 100).rounded(.up)))
        for excerpt in ExcerptPlan.excerpts(toLearn: [usable], usable: usable) {
            let cut = try #require(ExcerptPlan.captureFrames(for: excerpt, capture: capture, clock: clock, alignment: 0))
            let stereo = capture.stereo(frames: cut.frames)
            let frames = try extractor.frames(left: stereo.left, right: stereo.right, rate: rate, shouldContinue: { true })
            for span in excerpt.keep {
                let lower = max(Int((span.start * 100 - 1e-6).rounded(.up)), cut.firstStoredFrame)
                let upper = min(Int((span.end * 100 - 1e-6).rounded(.up)), line.count, cut.firstStoredFrame + frames.count)
                for k in lower..<max(lower, upper) { line[k] = frames[k - cut.firstStoredFrame] }
            }
        }

        let threshold = MelodyLine.defaultThreshold
        let range = 100..<6900
        var right = 0
        for f in range {
            guard let frame = line[f], frame.peak > threshold else { continue }
            if abs(frame.midi - testMelody(Double(f) * 0.01)) * 100 <= 30 { right += 1 }
        }
        let share = Double(right) / Double(range.count)
        #expect(share >= 0.95, "\(share * 100)% of frames are voiced and within 30 cents")

        // Slide the expected line against the read one: the best lag is where the frames sit on the grid.
        var best = (lag: 0.0, cost: Double.infinity)
        for step in -50...50 {
            let lag = Double(step) / 1000
            var total = 0.0
            var count = 0
            for f in range {
                guard let frame = line[f], frame.peak > threshold else { continue }
                let cents = (frame.midi - testMelody(Double(f) * 0.01 - lag)) * 100
                total += min(abs(Self.fold(cents)), 200)
                count += 1
            }
            let cost = total / Double(max(count, 1))
            if cost < best.cost { best = (lag, cost) }
        }
        #expect(abs(best.lag) <= 0.003, "best lag is \(best.lag * 1000) ms")
    }
}
