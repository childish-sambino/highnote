import Foundation
import Synchronization

/// What a capture heard and when, in host seconds in the tap's frame.
public struct CaptureTimes: Sendable, Equatable {
    /// The host time the capture was armed from.
    public var armedFrom: Double?
    /// The first frame that isn't exact silence.
    public var firstSound: Double?
    /// Where the captured audio ends.
    public var end: Double
    /// The start of the run of exact zeros at the end, when it lasts at least a quarter second.
    public var silenceFrom: Double?
    /// True once the capture stopped taking audio, because the stream broke or the cap was reached.
    public var sealed: Bool

    public init(armedFrom: Double?, firstSound: Double?, end: Double, silenceFrom: Double?, sealed: Bool) {
        self.armedFrom = armedFrom
        self.firstSound = firstSound
        self.end = end
        self.silenceFrom = silenceFrom
        self.sealed = sealed
    }
}

/// The stereo audio of one run, kept in memory as 16-bit samples and never written to disk.
///
/// Frame 0 is the first frame at or after the arming host time. Before the capture is armed it keeps what
/// arrives, so arming can drop the frames before the take's anchor. A break in the stream before arming starts the
/// capture over, and a break after arming seals it: audio after the break can't be placed on the same timeline.
public final class TapCapture: Sendable {
    static let blockSeconds = 10.0
    /// Frames of silence that make a trailing run worth reporting.
    private static let silenceSeconds = 0.25

    private struct State {
        /// Interleaved stereo, `blockFrames` frames per block.
        var blocks: [[Int16]] = []
        var frames = 0
        /// The host time of frame 0, taken from the first chunk stored.
        var anchorHost: Double?
        var armedFrom: Double?
        var sealed = false
        var firstSoundFrame: Int?
        var zeroRunStart: Int?
        var readIndex: Int64 = 0
    }

    public let sampleRate: Double
    private let blockFrames: Int
    private let maxFrames: Int
    private let state = Mutex(State())

    /// Nil when the rate isn't one a sound card could have, from 1 kHz to 1 MHz. A capture holds at most
    /// `maxSeconds`, or a trillion frames when that is larger.
    public init?(sampleRate: Double, maxSeconds: Double = 900) {
        guard sampleRate.isFinite, (1_000.0...1_000_000.0).contains(sampleRate), let blockFrames = Numeric.int(sampleRate * Self.blockSeconds)
        else { return nil }
        self.sampleRate = sampleRate
        self.blockFrames = blockFrames
        maxFrames = Numeric.int(min(sampleRate * max(maxSeconds, 0), 1e12)) ?? 0
    }

    /// The frames stored.
    public var frameCount: Int { state.withLock { $0.frames } }

    /// Stores a chunk of interleaved stereo. `restarted` says the stream broke before this chunk.
    public func appendStereo(_ interleaved: UnsafeBufferPointer<Float>, frames: Int, hostTime: Double, restarted: Bool) {
        guard frames > 0, interleaved.count >= frames * 2 else { return }
        state.withLock { s in
            guard !s.sealed else { return }
            // A host time that isn't a number can't place the chunk, so it counts as a break in the stream.
            guard hostTime.isFinite else {
                if s.frames > 0 {
                    if s.armedFrom != nil { s.sealed = true } else { s = State(readIndex: s.readIndex) }
                }
                return
            }
            if restarted && s.frames > 0 {
                if s.armedFrom != nil {
                    s.sealed = true
                    return
                }
                s = State(readIndex: s.readIndex)
            }

            // Frames before the arming time aren't part of the take.
            var first = 0
            var chunkHost = hostTime
            if let armedFrom = s.armedFrom, s.frames == 0, chunkHost < armedFrom {
                let ahead = (armedFrom - chunkHost) * sampleRate
                first = ahead >= Double(frames) ? frames : Int(ahead.rounded(.up))
                chunkHost += Double(first) / sampleRate
            }
            guard first < frames else { return }
            if s.frames == 0 { s.anchorHost = chunkHost }

            let room = maxFrames - s.frames
            let count = min(frames - first, room)
            for i in 0..<count {
                Self.push(
                    &s, left: Self.sample(interleaved[(first + i) * 2]), right: Self.sample(interleaved[(first + i) * 2 + 1]),
                    blockFrames: blockFrames)
            }
            if count < frames - first { s.sealed = true }
        }
    }

    /// A sample as 16 bits. A value that isn't a number is silence, and one past full scale is clipped.
    private static func sample(_ value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        return Int16(clamping: Int((min(max(value, -1), 1) * 32767).rounded()))
    }

    /// Makes the frame at or after `host` frame 0, dropping what came before it, and drops the same from audio that
    /// arrives later.
    public func arm(fromHost host: Double) {
        guard host.isFinite else { return }
        state.withLock { s in
            s.armedFrom = host
            guard let anchor = s.anchorHost, s.frames > 0 else { return }
            let ahead = (host - anchor) * sampleRate
            let drop = ahead <= 0 ? 0 : (ahead >= Double(s.frames) ? s.frames : Int(ahead.rounded(.up)))
            guard drop > 0 else { return }
            let kept = copy(s.blocks, frames: drop..<s.frames)
            s.blocks = []
            s.frames = 0
            s.firstSoundFrame = nil
            s.zeroRunStart = nil
            s.anchorHost = anchor + Double(drop) / sampleRate
            for i in 0..<(kept.count / 2) {
                Self.push(&s, left: kept[2 * i], right: kept[2 * i + 1], blockFrames: blockFrames)
            }
        }
    }

    public var times: CaptureTimes {
        state.withLock { s in
            let anchor = s.anchorHost ?? s.armedFrom ?? 0
            let silence = s.zeroRunStart.flatMap { start in
                Double(s.frames - start) / sampleRate >= Self.silenceSeconds ? anchor + Double(start) / sampleRate : nil
            }
            return CaptureTimes(
                armedFrom: s.armedFrom, firstSound: s.firstSoundFrame.map { anchor + Double($0) / sampleRate },
                end: anchor + Double(s.frames) / sampleRate, silenceFrom: silence, sealed: s.sealed)
        }
    }

    /// Where `host` falls among the frames, as a fractional frame index. It can be negative or past the end, and
    /// is not a number when `host` isn't.
    public func frame(atHost host: Double) -> Double {
        let anchor = state.withLock { $0.anchorHost ?? $0.armedFrom ?? 0 }
        return (host - anchor) * sampleRate
    }

    /// The host time of the start of frame `frame`, the inverse of `frame(atHost:)`.
    public func host(ofFrame frame: Double) -> Double {
        let anchor = state.withLock { $0.anchorHost ?? $0.armedFrom ?? 0 }
        return anchor + frame / sampleRate
    }

    /// The channels of `frames`, clamped to what is stored, as floats in -1...1.
    public func stereo(frames: Range<Int>) -> (left: [Float], right: [Float]) {
        state.withLock { s in
            let range = max(0, frames.lowerBound)..<min(s.frames, max(frames.upperBound, 0))
            guard range.lowerBound < range.upperBound else { return ([], []) }
            var left = [Float](repeating: 0, count: range.count)
            var right = [Float](repeating: 0, count: range.count)
            for (i, frame) in range.enumerated() {
                let block = s.blocks[frame / blockFrames]
                let at = (frame % blockFrames) * 2
                left[i] = Float(block[at]) / 32768
                right[i] = Float(block[at + 1]) / 32768
            }
            return (left, right)
        }
    }

    /// Takes what a stereo ring holds beyond what an earlier call took, and keeps its place in the ring.
    public func drain(from ring: SampleRing) {
        guard ring.channels == 2 else { return }
        let index = state.withLock { $0.readIndex }
        guard let read = ring.read(after: index) else { return }
        read.samples.withUnsafeBufferPointer { samples in
            appendStereo(
                samples, frames: samples.count / 2, hostTime: read.hostTime(ofIndex: read.startIndex),
                restarted: read.restarted)
        }
        state.withLock { $0.readIndex = read.endIndex }
    }

    /// Appends one frame and keeps the first-sound and trailing-silence bookkeeping.
    private static func push(_ s: inout State, left: Int16, right: Int16, blockFrames: Int) {
        let frame = s.frames
        if frame / blockFrames == s.blocks.count {
            var block: [Int16] = []
            block.reserveCapacity(blockFrames * 2)
            s.blocks.append(block)
        }
        s.blocks[frame / blockFrames].append(left)
        s.blocks[frame / blockFrames].append(right)
        s.frames += 1
        if left != 0 || right != 0 {
            if s.firstSoundFrame == nil { s.firstSoundFrame = frame }
            s.zeroRunStart = nil
        } else if s.zeroRunStart == nil {
            s.zeroRunStart = frame
        }
    }

    /// Interleaved samples of `frames` out of `blocks`.
    private func copy(_ blocks: [[Int16]], frames: Range<Int>) -> [Int16] {
        var result: [Int16] = []
        result.reserveCapacity(frames.count * 2)
        for frame in frames {
            let block = blocks[frame / blockFrames]
            let at = (frame % blockFrames) * 2
            result.append(block[at])
            result.append(block[at + 1])
        }
        return result
    }
}
