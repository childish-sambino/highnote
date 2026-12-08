import Foundation

/// Turns the tap's ring into a 16 kHz window for the model, and maps positions in that window back to host time.
public final class TargetAudioFeed {
    public static let windowSamples = 20_320
    public static let hop = 160

    private let ring: SampleRing
    private let resampler: TapResampler
    private var readIndex: Int64 = 0
    private var segmentInputStart: Int64 = 0
    private var segmentSamples: Int64 = 0
    private var buffer = [Float](repeating: 0, count: windowSamples + hop)
    private var anchorIndex: Int64 = 0
    private var anchorHostTime = 0.0
    private var hasSegment = false
    private var leadingZeroSamples = 0
    private var sawNonzeroSample = false

    public private(set) var segmentID = 0
    /// Consecutive input samples that were exactly zero, to tell a silent tap from a quiet song.
    public private(set) var silentInputSamples = 0
    /// The host time of the current segment's first input sample.
    public private(set) var segmentStartHostTime = 0.0
    /// The host time one past the newest input sample read.
    public private(set) var newestInputHostTime = 0.0

    /// How long the current segment's input stayed exactly zero before its first nonzero sample, or nil until
    /// one arrives.
    public var leadingZeroSeconds: Double? {
        sawNonzeroSample ? Double(leadingZeroSamples) / ring.sampleRate : nil
    }

    public init?(ring: SampleRing) {
        guard let resampler = TapResampler(inputRate: ring.sampleRate) else { return nil }
        self.ring = ring
        self.resampler = resampler
    }

    /// Pulls new audio from the ring. Returns whether any 16 kHz samples were added.
    public func update() -> Bool {
        guard let read = ring.read(after: readIndex) else { return false }
        if !hasSegment || read.restarted {
            hasSegment = true
            segmentInputStart = read.startIndex
            resampler.reset()
            for i in buffer.indices { buffer[i] = 0 }
            segmentSamples = 0
            segmentID += 1
            segmentStartHostTime = read.hostTime(ofIndex: read.startIndex)
            leadingZeroSamples = 0
            sawNonzeroSample = false
        }
        readIndex = read.endIndex
        anchorIndex = read.anchorIndex
        anchorHostTime = read.anchorHostTime
        newestInputHostTime = read.hostTime(ofIndex: read.endIndex)

        for sample in read.samples {
            silentInputSamples = sample == 0 ? silentInputSamples + 1 : 0
            if !sawNonzeroSample {
                if sample == 0 {
                    leadingZeroSamples += 1
                } else {
                    sawNonzeroSample = true
                }
            }
        }

        let converted = resampler.convert(read.samples)
        guard !converted.isEmpty else { return false }
        buffer.append(contentsOf: converted)
        buffer.removeFirst(buffer.count - (Self.windowSamples + Self.hop))
        segmentSamples += Int64(converted.count)
        return true
    }

    /// The newest window whose end falls on a frame boundary of the segment. `end` is the segment sample index
    /// one past the window's last sample.
    public func alignedWindow() -> (samples: ArraySlice<Float>, end: Int64) {
        let hop = Int64(Self.hop)
        let end = segmentSamples / hop * hop
        let drop = Int(segmentSamples - end)
        let upper = buffer.count - drop
        return (buffer[(upper - Self.windowSamples)..<upper], end)
    }

    /// The host time of segment sample `j`. Negative indexes fall in the zero fill before the segment.
    public func hostTime(ofSegmentSample j: Int64) -> Double {
        let input = Double(segmentInputStart) + Double(j) * ring.sampleRate / TapResampler.outputRate
        return anchorHostTime + (input - Double(anchorIndex)) / ring.sampleRate
    }
}
