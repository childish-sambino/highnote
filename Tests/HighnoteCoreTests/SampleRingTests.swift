import AudioToolbox
import Testing

@testable import HighnoteCore

@Suite struct SampleRingTests {
    @Test func downmixReadsInterleavedAndSeparateChannels() throws {
        let frames = 64

        // One buffer holding both channels, L R L R ...
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            interleaved[2 * i] = 0.5
            interleaved[2 * i + 1] = -0.1
        }
        let ring = SampleRing(capacity: 1024, sampleRate: 48_000)
        interleaved.withUnsafeMutableBytes { bytes in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            ring.writeDownmix(list.unsafePointer, hostTime: 1)
        }
        let first = try #require(ring.read(after: 0))
        #expect(first.samples.count == frames)
        #expect(first.samples.allSatisfy { abs($0 - 0.2) < 1e-6 })

        // Two buffers, one channel each.
        var left = [Float](repeating: 0.5, count: frames)
        var right = [Float](repeating: -0.1, count: frames)
        left.withUnsafeMutableBytes { leftBytes in
            right.withUnsafeMutableBytes { rightBytes in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(leftBytes.count), mData: leftBytes.baseAddress)
                list[1] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(rightBytes.count), mData: rightBytes.baseAddress)
                ring.writeDownmix(list.unsafePointer, hostTime: 1 + Double(frames) / 48_000)
            }
        }
        let second = try #require(ring.read(after: first.endIndex))
        #expect(second.samples.count == frames)
        #expect(second.samples.allSatisfy { abs($0 - 0.2) < 1e-6 })
        #expect(!second.restarted)
    }

    @Test func stereoKeepsChannelsAndHostTimes() throws {
        let frames = 64
        let ring = SampleRing(capacity: 4096, sampleRate: 48_000, channels: 2)

        // One buffer holding both channels, L R L R ..., where the channels differ.
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            interleaved[2 * i] = 0.5 + Float(i) / 1000
            interleaved[2 * i + 1] = -0.25
        }
        interleaved.withUnsafeMutableBytes { bytes in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            ring.writeStereo(list.unsafePointer, hostTime: 10)
        }
        let first = try #require(ring.read(after: 0))
        #expect(first.samples.count == frames * 2 && first.channels == 2)
        #expect(first.endIndex == Int64(frames))
        #expect((0..<frames).allSatisfy { i in
            abs(first.samples[2 * i] - (0.5 + Float(i) / 1000)) < 1e-6 && abs(first.samples[2 * i + 1] + 0.25) < 1e-6
        })

        // Two buffers, one channel each, starting where the first chunk ended.
        var left = [Float](repeating: 0.75, count: frames)
        var right = [Float](repeating: -0.5, count: frames)
        let nextHost = 10 + Double(frames) / 48_000
        left.withUnsafeMutableBytes { leftBytes in
            right.withUnsafeMutableBytes { rightBytes in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(leftBytes.count), mData: leftBytes.baseAddress)
                list[1] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(rightBytes.count), mData: rightBytes.baseAddress)
                ring.writeStereo(list.unsafePointer, hostTime: nextHost)
            }
        }
        let second = try #require(ring.read(after: first.endIndex))
        #expect(second.samples.count == frames * 2)
        #expect((0..<frames).allSatisfy { abs(second.samples[2 * $0] - 0.75) < 1e-6 && abs(second.samples[2 * $0 + 1] + 0.5) < 1e-6 })
        #expect(!second.restarted)
        #expect(abs(second.hostTime(ofIndex: second.startIndex) - nextHost) < 1e-9)

        // A chunk 30 ms after where the last one ended starts a new segment.
        var third = [Float](repeating: 0.1, count: frames * 2)
        third.withUnsafeMutableBytes { bytes in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            ring.writeStereo(list.unsafePointer, hostTime: nextHost + Double(frames) / 48_000 + 0.03)
        }
        let jumped = try #require(ring.read(after: second.endIndex))
        #expect(jumped.restarted)
    }

    @Test func readsAcrossTheWrapInOrderAndKeepsNumbersFinite() throws {
        // Mono, with a chunk that ends where the ring wraps and one that spans the wrap.
        let mono = SampleRing(capacity: 100, sampleRate: 48_000)
        let ramp = (0..<250).map { Float($0) }
        ramp[0..<70].withUnsafeBufferPointer { mono.write($0, hostTime: 0) }
        let first = try #require(mono.read(after: 0))
        #expect(first.samples == Array(ramp[0..<70]))
        ramp[70..<130].withUnsafeBufferPointer { mono.write($0, hostTime: 70 / 48_000) }
        let wrapped = try #require(mono.read(after: first.endIndex))
        #expect(wrapped.samples == Array(ramp[70..<130]) && !wrapped.restarted)
        // More than a ring's worth between reads keeps the newest frames and says so.
        ramp[130..<250].withUnsafeBufferPointer { mono.write($0, hostTime: 130 / 48_000) }
        let overrun = try #require(mono.read(after: wrapped.endIndex))
        #expect(overrun.samples == Array(ramp[150..<250]) && overrun.restarted && overrun.startIndex == 150)

        // Stereo, with values that aren't numbers.
        let ring = SampleRing(capacity: 100, sampleRate: 48_000, channels: 2)
        var pairs = [Float](repeating: 0, count: 2 * 80)
        for i in 0..<80 { pairs[2 * i] = Float(i); pairs[2 * i + 1] = -Float(i) }
        pairs[2 * 5] = .nan
        pairs[2 * 6 + 1] = .infinity
        writeInterleaved(ring, pairs, hostTime: 0)
        let one = try #require(ring.read(after: 0))
        writeInterleaved(ring, pairs, hostTime: 80 / 48_000)
        let two = try #require(ring.read(after: one.endIndex))
        #expect(one.samples[2 * 5] == 0 && one.samples[2 * 6 + 1] == 0 && one.samples[2 * 7] == 7)
        #expect(two.samples.count == 160 && two.samples[2 * 3 + 1] == -3 && two.samples[2 * 79] == 79)
        #expect(two.samples.allSatisfy { $0.isFinite })
    }

    @Test(arguments: [1, 2])
    func aWriteBetweenTheLookAndTheCopyIsLeftForTheNextRead(channels: Int) throws {
        let ring = SampleRing(capacity: 20_000, sampleRate: 48_000, channels: channels)
        let total = 9_000
        let values = (0..<total * channels).map { Float($0 % 977) }
        func write(_ range: Range<Int>) {
            if channels == 1 {
                values[range].withUnsafeBufferPointer { ring.write($0, hostTime: Double(range.lowerBound) / 48_000) }
            } else {
                writeInterleaved(ring, Array(values[(range.lowerBound * 2)..<(range.upperBound * 2)]), hostTime: Double(range.lowerBound) / 48_000)
            }
        }
        write(0..<3_000)

        // 6,000 more frames land after the read has sized its buffer, which has room for only 100 more.
        let first = try #require(
            ring.read(after: 0, slack: 100, beforeCopy: { write(3_000..<total) }))
        #expect(first.samples.count == 3_100 * channels)

        // The next read starts where the first ended and takes the rest, in order and not marked as a break.
        let second = try #require(ring.read(after: first.endIndex))
        #expect(second.startIndex == 3_100 && !second.restarted)
        #expect(first.samples + second.samples == values)
    }
}
