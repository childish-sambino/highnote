import Foundation
import Testing

@testable import HighnoteCore

@Suite struct TapCaptureTests {
    private static let rate = 48_000.0
    private static let chunk = 512

    /// Feeds `seconds` of a 440 Hz tone at 0.3, silent for the first `leading` seconds and the last `trailing`,
    /// in 512-frame chunks starting at host time `host`. Returns the host time after the last chunk.
    @discardableResult
    private func feed(
        _ capture: TapCapture, seconds: Double, host: Double, leading: Double = 0, trailing: Double = 0,
        restartedFirst: Bool = false
    ) -> Double {
        let total = Int(seconds * Self.rate)
        var frame = 0
        var restarted = restartedFirst
        while frame < total {
            let count = min(Self.chunk, total - frame)
            var samples = [Float](repeating: 0, count: count * 2)
            for i in 0..<count {
                let time = Double(frame + i) / Self.rate
                guard time >= leading, time < seconds - trailing else { continue }
                let value = Float(0.3 * sin(2 * Double.pi * 440 * time))
                samples[2 * i] = value
                samples[2 * i + 1] = -value
            }
            samples.withUnsafeBufferPointer {
                capture.appendStereo($0, frames: count, hostTime: host + Double(frame) / Self.rate, restarted: restarted)
            }
            restarted = false
            frame += count
        }
        return host + seconds
    }

    @Test func sealsOnADiscontinuityAfterArmingAndTracksSilence() throws {
        let capture = try #require(TapCapture(sampleRate: Self.rate))
        capture.arm(fromHost: 100)
        let end = feed(capture, seconds: 30, host: 100, leading: 0.4, trailing: 1)

        let times = capture.times
        let chunk = Double(Self.chunk) / Self.rate
        #expect(abs((times.firstSound ?? .nan) - 100.4) <= chunk)
        #expect(abs((times.silenceFrom ?? .nan) - 129) <= chunk)
        #expect(abs(times.end - end) < 1e-6)
        #expect(!times.sealed)
        #expect(capture.frameCount == 30 * 48_000)
        // Left and right come back as they went in.
        let (left, right) = capture.stereo(frames: 24_000..<24_100)
        #expect(left.count == 100 && zip(left, right).allSatisfy { abs($0 + $1) < 1e-4 } && left.contains { abs($0) > 0.1 })

        // A gap after arming seals the capture where the gap began, and later audio is ignored.
        feed(capture, seconds: 5, host: 140, restartedFirst: true)
        #expect(capture.times.sealed)
        #expect(capture.frameCount == 30 * 48_000)
        #expect(abs(capture.times.end - end) < 1e-6)
    }

    @Test func aGapBeforeArmingStartsOverAndArmingDropsEarlierFrames() throws {
        let capture = try #require(TapCapture(sampleRate: Self.rate))
        feed(capture, seconds: 5, host: 50)
        // The stream broke before the take began, so what came before is gone.
        feed(capture, seconds: 6, host: 200, restartedFirst: true)
        #expect(capture.frameCount == 6 * 48_000)
        #expect(!capture.times.sealed)

        capture.arm(fromHost: 202)
        #expect(capture.frameCount == 4 * 48_000)
        #expect(abs(capture.times.end - 206) < 1e-6)
        #expect(abs(capture.frame(atHost: 202)) < 1e-6)
        #expect(abs(capture.host(ofFrame: 48_000) - 203) < 1e-9)
        #expect(capture.times.armedFrom == 202)

        // Audio that arrives after arming and starts before it is trimmed to it too.
        let late = try #require(TapCapture(sampleRate: Self.rate))
        late.arm(fromHost: 301)
        feed(late, seconds: 3, host: 300)
        #expect(abs(late.frameCount - 2 * 48_000) <= 1)
        #expect(abs(late.frame(atHost: 301)) < 1e-6)
    }

    @Test func theCapSealsTheCapture() throws {
        let capture = try #require(TapCapture(sampleRate: Self.rate, maxSeconds: 3))
        capture.arm(fromHost: 0)
        feed(capture, seconds: 5, host: 0)
        #expect(capture.times.sealed)
        #expect(capture.frameCount == 3 * 48_000)
        #expect(abs(capture.times.end - 3) < 1e-6)
    }

    @Test func samplesThatAreNotNumbersOrAreHugeAreStoredSafely() throws {
        let capture = try #require(TapCapture(sampleRate: Self.rate))
        capture.arm(fromHost: 0)
        let odd: [Float] = [
            .nan, 0.5, .infinity, -0.5, -.infinity, 0.25, 1e30, -1e30, .greatestFiniteMagnitude, -.greatestFiniteMagnitude,
            1.5, -1.5,
        ]
        odd.withUnsafeBufferPointer { capture.appendStereo($0, frames: odd.count / 2, hostTime: 0, restarted: false) }

        let (left, right) = capture.stereo(frames: 0..<6)
        // Not a number or infinite is silence, and anything past full scale is clipped to it.
        let full = Float(32767) / 32768
        #expect(left == [0, 0, 0, full, full, full])
        #expect(right == [0.5, -0.5, 0.25, -full, -full, -full])
        #expect(capture.frameCount == 6)
    }

    @Test func aHostTimeThatIsNotANumberCountsAsABreak() throws {
        let capture = try #require(TapCapture(sampleRate: Self.rate))
        capture.arm(fromHost: .nan)
        #expect(capture.times.armedFrom == nil)
        capture.arm(fromHost: 0)
        feed(capture, seconds: 1, host: 0)
        let chunk = [Float](repeating: 0.1, count: 1024)
        chunk.withUnsafeBufferPointer { capture.appendStereo($0, frames: 512, hostTime: .nan, restarted: false) }
        #expect(capture.times.sealed)
        #expect(capture.frameCount == 48_000)
        #expect(TapCapture(sampleRate: .nan) == nil && TapCapture(sampleRate: 0) == nil && TapCapture(sampleRate: 1e12) == nil)
    }

    @Test func aHostTimeThatIsNotANumberBeforeArmingStartsTheCaptureOver() throws {
        let capture = try #require(TapCapture(sampleRate: Self.rate))
        feed(capture, seconds: 2, host: 0)
        #expect(capture.frameCount == 96_000)
        let chunk = [Float](repeating: 0.1, count: 1024)
        chunk.withUnsafeBufferPointer { capture.appendStereo($0, frames: 512, hostTime: .nan, restarted: false) }
        #expect(capture.frameCount == 0)
        // Audio that follows is placed by its own host time, and arming drops what came before it.
        feed(capture, seconds: 3, host: 50)
        capture.arm(fromHost: 51)
        #expect(capture.frameCount == 2 * 48_000)
        #expect(!capture.times.sealed)
    }

    @Test func drainTakesEveryFrameOnceAndTheFirstReadIsNotABreak() throws {
        let ring = SampleRing(capacity: 48_000, sampleRate: Self.rate, channels: 2)
        let capture = try #require(TapCapture(sampleRate: Self.rate))
        capture.arm(fromHost: 100)

        // Left counts up by frame and right counts down, in 1,234-frame writes drained in steps that don't line up.
        var written = 0
        for write in 0..<40 {
            let frames = 1234
            var samples = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                samples[2 * i] = Float((written + i) % 30_000) / 32768
                samples[2 * i + 1] = -Float((written + i) % 30_000) / 32768
            }
            writeInterleaved(ring, samples, hostTime: 100 + Double(written) / Self.rate)
            written += frames
            if write % 3 == 0 { capture.drain(from: ring) }
        }
        capture.drain(from: ring)

        #expect(capture.frameCount == written)
        #expect(!capture.times.sealed)
        let (left, right) = capture.stereo(frames: 0..<written)
        // Each frame holds its own count at 16 bits, once.
        func stored(_ frame: Int) -> Float { Float(Int((Float(frame % 30_000) / 32768 * 32767).rounded())) / 32768 }
        #expect((0..<written).allSatisfy { left[$0] == stored($0) && right[$0] == -stored($0) })
        #expect(abs(capture.times.end - (100 + Double(written) / Self.rate)) < 1e-6)
    }

    @Test func aRingThatOverranSealsAnArmedCapture() throws {
        let ring = SampleRing(capacity: 1000, sampleRate: Self.rate, channels: 2)
        let capture = try #require(TapCapture(sampleRate: Self.rate))
        capture.arm(fromHost: 0)
        writeInterleaved(ring, [Float](repeating: 0.1, count: 1200), hostTime: 0)
        capture.drain(from: ring)
        #expect(capture.frameCount == 600 && !capture.times.sealed)

        // More arrives than the ring holds before the next drain, so frames are lost.
        writeInterleaved(ring, [Float](repeating: 0.1, count: 5000), hostTime: 600 / Self.rate)
        capture.drain(from: ring)
        #expect(capture.times.sealed)
        #expect(capture.frameCount == 600)
    }
}
