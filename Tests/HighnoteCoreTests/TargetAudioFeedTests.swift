import Foundation
import Testing

@testable import HighnoteCore

@Suite struct TargetAudioFeedTests {
    static let rate = 48_000.0
    static let chunk = 512

    /// Writes `samples` in 512-frame chunks starting at host time `start`, calling `update` every 5 chunks.
    /// Returns the host time just after the last sample.
    static func feed(_ samples: [Float], from start: Double, ring: SampleRing, feed: TargetAudioFeed) -> Double {
        var chunks = 0
        for first in stride(from: 0, to: samples.count, by: chunk) {
            let piece = Array(samples[first..<min(first + chunk, samples.count)])
            piece.withUnsafeBufferPointer { ring.write($0, hostTime: start + Double(first) / rate) }
            chunks += 1
            if chunks % 5 == 0 { _ = feed.update() }
        }
        _ = feed.update()
        return start + Double(samples.count) / rate
    }

    static func peakIndex(_ window: ArraySlice<Float>) -> Int {
        window.indices.max { abs(window[$0]) < abs(window[$1]) }! - window.startIndex
    }

    @Test func clickMapsBackToItsHostTime() throws {
        let ring = SampleRing(capacity: Int(Self.rate * 4), sampleRate: Self.rate)
        let feed = try #require(TargetAudioFeed(ring: ring))
        var samples = [Float](repeating: 0, count: Int(Self.rate * 2))
        samples[72_000] = 1
        _ = Self.feed(samples, from: 50, ring: ring, feed: feed)

        let (window, end) = feed.alignedWindow()
        let segmentSample = end - Int64(TargetAudioFeed.windowSamples) + Int64(Self.peakIndex(window))
        let seconds = feed.hostTime(ofSegmentSample: segmentSample)
        #expect(abs(seconds - 51.5) < 0.0001, "click maps to \(seconds), expected 51.5")
    }

    @Test func pauseStartsANewSegment() throws {
        let ring = SampleRing(capacity: Int(Self.rate * 4), sampleRate: Self.rate)
        let feed = try #require(TargetAudioFeed(ring: ring))
        let tone = (0..<Int(Self.rate)).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / Self.rate)) }
        _ = Self.feed(tone, from: 10, ring: ring, feed: feed)
        #expect(feed.segmentID == 1)

        var resumed = [Float](repeating: 0, count: 10 * Self.chunk)
        resumed[Self.chunk + 100] = 1
        _ = Self.feed(resumed, from: 20, ring: ring, feed: feed)
        #expect(feed.segmentID == 2)
        #expect(abs(feed.segmentStartHostTime - 20.0) < 1e-6)
        #expect(feed.leadingZeroSeconds == Double(Self.chunk + 100) / Self.rate)
        #expect(abs(feed.newestInputHostTime - (20 + Double(10 * Self.chunk) / Self.rate)) < 1e-6)

        let (window, end) = feed.alignedWindow()
        let firstSample = end - Int64(TargetAudioFeed.windowSamples)
        let segmentStart = Int(-firstSample)  // window index of segment sample 0
        #expect(segmentStart > 0)
        #expect(window.prefix(segmentStart).allSatisfy { $0 == 0 }, "samples from before the pause leaked in")

        let seconds = feed.hostTime(ofSegmentSample: firstSample + Int64(Self.peakIndex(window)))
        let expected = 20 + Double(Self.chunk + 100) / Self.rate
        #expect(abs(seconds - expected) < 0.0001, "click maps to \(seconds), expected \(expected)")
    }
}
