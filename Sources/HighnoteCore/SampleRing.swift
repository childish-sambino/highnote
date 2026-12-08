import AudioToolbox
import Foundation
import Synchronization

/// A Float32 ring of mono or stereo frames, written from a real-time audio thread and read from a worker. Frames
/// carry a running index, and each chunk's host time anchors the index to the clock. A jump in host time starts a
/// new segment.
public final class SampleRing: Sendable {
    public struct Read: Sendable {
        /// Interleaved when the ring has two channels.
        public var samples: [Float]
        public var channels: Int
        public var startIndex: Int64
        /// True when samples were dropped or the stream jumped since the last read, so the reader must start over.
        public var restarted: Bool
        public var anchorIndex: Int64
        public var anchorHostTime: Double
        public var sampleRate: Double

        public var endIndex: Int64 { startIndex + Int64(samples.count / channels) }

        public func hostTime(ofIndex index: Int64) -> Double {
            anchorHostTime + Double(index - anchorIndex) / sampleRate
        }
    }

    private struct State {
        var storage: [Float]
        var totalWritten: Int64 = 0
        var lastChunkStart: Int64 = 0
        var lastChunkFrames = 0
        var lastChunkHostTime = 0.0
        var segmentStart: Int64 = 0
        var hasWritten = false
    }

    /// A chunk that starts this far (seconds) from where the last one ended begins a new segment.
    private static let gapTolerance = 0.02

    public let sampleRate: Double
    public let channels: Int
    private let capacity: Int
    private let state: Mutex<State>

    /// `capacity` is in frames. Storage holds `capacity * channels` floats.
    public init(capacity: Int, sampleRate: Double, channels: Int = 1) {
        self.capacity = capacity
        self.sampleRate = sampleRate
        self.channels = channels
        state = Mutex(State(storage: [Float](repeating: 0, count: capacity * channels)))
    }

    public func write(_ samples: UnsafeBufferPointer<Float>, hostTime: Double) {
        append(frames: samples.count, hostTime: hostTime) { index, _ in samples[index] }
    }

    /// Stores the mean across channels, in a mono ring. One buffer holding several channels is interleaved, and
    /// several buffers are one channel each.
    public func writeDownmix(_ list: UnsafePointer<AudioBufferList>, hostTime: Double) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first else { return }
        let channels = max(1, Int(first.mNumberChannels))
        if buffers.count == 1 {
            guard let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            append(frames: frames, hostTime: hostTime) { index, _ in
                var sum: Float = 0
                for c in 0..<channels { sum += data[index * channels + c] }
                return sum / Float(channels)
            }
        } else {
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            append(frames: frames, hostTime: hostTime) { index, _ in
                var sum: Float = 0
                var count: Float = 0
                for buffer in buffers {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self),
                        index < Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                    else { continue }
                    sum += data[index]
                    count += 1
                }
                return count > 0 ? sum / count : 0
            }
        }
    }

    /// Stores channels 0 and 1, in a stereo ring. One buffer holding several channels is interleaved, and several
    /// buffers are one channel each. A mono source's only channel goes to both.
    public func writeStereo(_ list: UnsafePointer<AudioBufferList>, hostTime: Double) {
        guard channels == 2 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first else { return }
        let sourceChannels = max(1, Int(first.mNumberChannels))
        if buffers.count == 1 {
            guard let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * sourceChannels)
            append(frames: frames, hostTime: hostTime) { index, channel in
                data[index * sourceChannels + (sourceChannels > 1 ? channel : 0)]
            }
        } else {
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            append(frames: frames, hostTime: hostTime) { index, channel in
                let buffer = buffers[min(channel, buffers.count - 1)]
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self),
                    index < Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                else { return 0 }
                return data[index]
            }
        }
    }

    private func append(frames: Int, hostTime: Double, sample: (_ frame: Int, _ channel: Int) -> Float) {
        guard frames > 0 else { return }
        state.withLock { s in
            let expected = s.lastChunkHostTime + Double(s.lastChunkFrames) / sampleRate
            // A host time that isn't a number is taken as where the last chunk ended.
            let hostTime = hostTime.isFinite ? hostTime : expected
            if !s.hasWritten || abs(hostTime - expected) > Self.gapTolerance {
                s.segmentStart = s.totalWritten
            }
            // A chunk longer than the ring keeps only its newest samples.
            let skipped = max(0, frames - capacity)
            let total = Int(s.totalWritten)
            for i in skipped..<frames {
                let slot = ((total + i) % capacity) * channels
                for c in 0..<channels { s.storage[slot + c] = Numeric.finiteOrZero(sample(i, c)) }
            }
            s.lastChunkStart = s.totalWritten
            s.lastChunkFrames = frames
            s.lastChunkHostTime = hostTime
            s.totalWritten += Int64(frames)
            s.hasWritten = true
        }
    }

    /// Frames beyond what was waiting at the first look that `read` has room for, so a write that lands between
    /// the look and the copy rarely leaves anything for the next read.
    private static let readSlack = 4096

    /// Every frame written since `index`, or nil when nothing new has arrived. The result holds at most what was
    /// waiting at the first look plus a small margin: a write that lands later than that is left for the next read,
    /// since an allocation under the lock would hold up the audio thread's writes.
    public func read(after index: Int64) -> Read? {
        read(after: index, slack: Self.readSlack, beforeCopy: nil)
    }

    /// `beforeCopy` runs between the first look and the copy, with no lock held, so a test can write there.
    func read(after index: Int64, slack: Int, beforeCopy: (() -> Void)?) -> Read? {
        // The buffer is allocated before the lock is taken, which the audio thread's writes also need.
        let waiting = state.withLock { s in Int(min(max(s.totalWritten - index, 0), Int64(capacity))) }
        guard waiting > 0 else { return nil }
        var samples = [Float](repeating: 0, count: (waiting + slack) * channels)
        beforeCopy?()

        let found = state.withLock { s -> (start: Int64, restarted: Bool, count: Int, anchor: Int64, host: Double)? in
            guard s.totalWritten > index else { return nil }
            var start = max(index, s.totalWritten - Int64(capacity))
            var restarted = start > index
            // A segment that began at or after `index` has none of its samples read yet.
            if s.segmentStart >= index {
                start = max(start, s.segmentStart)
                restarted = true
            }
            // What doesn't fit stays for the next read, which starts where this one ends.
            let count = min(Int(s.totalWritten - start), samples.count / channels)
            // The ring wraps, so the frames are at most two runs.
            let from = Int(start % Int64(capacity))
            let firstRun = min(count, capacity - from)
            s.storage.withUnsafeBufferPointer { ring in
                samples.withUnsafeMutableBufferPointer { out in
                    guard let ring = ring.baseAddress, let out = out.baseAddress else { return }
                    out.update(from: ring + from * channels, count: firstRun * channels)
                    if count > firstRun { (out + firstRun * channels).update(from: ring, count: (count - firstRun) * channels) }
                }
            }
            return (start, restarted, count, s.lastChunkStart, s.lastChunkHostTime)
        }
        guard let found else { return nil }
        samples.removeLast(samples.count - found.count * channels)
        return Read(
            samples: samples, channels: channels, startIndex: found.start, restarted: found.restarted,
            anchorIndex: found.anchor, anchorHostTime: found.host, sampleRate: sampleRate)
    }
}
