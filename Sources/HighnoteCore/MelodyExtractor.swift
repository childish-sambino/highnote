import Foundation

/// One 10 ms frame of a song's melody: the pitch RMVPE read from the isolated vocal, and the strength of its
/// salience peak. It encodes as `[midi, peak]`, to 2 and 3 decimals.
public struct MelodyFrame: Codable, Sendable, Equatable {
    public var midi: Double
    public var peak: Double

    public init(midi: Double, peak: Double) {
        self.midi = midi
        self.peak = peak
    }

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        midi = try container.decode(Double.self)
        peak = try container.decode(Double.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode((midi * 1e2).rounded() / 1e2)
        try container.encode((peak * 1e3).rounded() / 1e3)
    }
}

/// How a stored melody line is read.
public enum MelodyLine {
    public static let frameSeconds = 0.01
    /// A frame is stored when its salience peak is above this, so a later change to the voicing threshold needs no
    /// relearning.
    public static let floor = 0.03
    public static let defaultThreshold = 0.2

    /// The peak a stored frame must exceed to count as voiced: the `learnedVoicingThreshold` default when it is a
    /// number from 0.03 to 0.9, else 0.2.
    public static var threshold: Double {
        guard let value = UserDefaults.standard.object(forKey: "learnedVoicingThreshold") as? Double,
            value.isFinite, (floor...0.9).contains(value)
        else { return defaultThreshold }
        return value
    }
}

/// Reads a song's melody out of its audio: separates the vocal with a `VocalSeparator`, then runs RMVPE over it.
/// Confined to one queue, like the models it holds.
public final class MelodyExtractor {
    /// Where the time went in the calls so far.
    public struct Timing: Equatable {
        public var separation = 0.0
        public var melody = 0.0
    }

    static let segmentStride = 257_985

    public private(set) var timing = Timing()

    private let separator: any VocalSeparator
    private let pitch: RMVPEModel

    public init(separator: any VocalSeparator, pitch: RMVPEModel) {
        self.separator = separator
        self.pitch = pitch
    }

    /// Lets go of the vocal separator's memory, which a `VocalModel` gives back and a later `reload` takes again.
    /// Call it when nothing is waiting to be read.
    public func releaseSeparator() {
        separator.release()
    }

    /// The melody frames of an excerpt of stereo audio at `rate`: frame f is at f × 0.01 s after the first input
    /// sample. A silent excerpt gives all nil without running the model. `shouldContinue` is asked before each
    /// separation segment, and a false answer throws `CancellationError`. A separator that answers with a NaN or an
    /// infinity fails the excerpt with `nonFiniteOutput`, so a stretch of silence is never stored as learned.
    public func frames(left: [Float], right: [Float], rate: Double, shouldContinue: () -> Bool) throws -> [MelodyFrame?] {
        let started = DispatchTime.now().uptimeNanoseconds
        guard let stem = try Self.separatedStereo(
            left: left, right: right, rate: rate, separator: separator, shouldContinue: shouldContinue)
        else {
            return [MelodyFrame?](repeating: nil, count: Self.frameCount(samples: left.count, rate: rate))
        }
        let separated = DispatchTime.now().uptimeNanoseconds
        timing.separation += Double(separated - started) / 1e9

        var mono = [Float](repeating: 0, count: stem.left.count)
        for i in 0..<mono.count { mono[i] = (stem.left[i] + stem.right[i]) / 2 }
        guard let resampler = TapResampler(inputRate: VocalModel.sampleRate) else { throw MelodyExtractorError.resampler }
        let samples = resampler.convertAll(mono)
        guard samples.count > MelFrontEnd.fftSize / 2 else {
            return [MelodyFrame?](repeating: nil, count: Self.frameCount(samples: left.count, rate: rate))
        }
        let result = try Self.pitchFrames(logMel: MelFrontEnd().logMel(samples[...]), pitch: pitch)
        timing.melody += Double(DispatchTime.now().uptimeNanoseconds - separated) / 1e9
        return result
    }

    static func validRate(_ rate: Double) -> Bool {
        rate.isFinite && (1_000.0...1_000_000.0).contains(rate)
    }

    /// How many frames `frames` returns for `samples` input samples at `rate`.
    static func frameCount(samples: Int, rate: Double) -> Int {
        let separated = rate == VocalModel.sampleRate ? samples : Int((Double(samples) * VocalModel.sampleRate / rate).rounded())
        return 1 + Int((Double(separated) * TapResampler.outputRate / VocalModel.sampleRate).rounded()) / MelFrontEnd.hop
    }

    /// The vocal of a stereo excerpt as 44.1 kHz stereo, or nil when the excerpt is silent. The excerpt is
    /// resampled, normalized by its mono mean and standard deviation, separated in overlapping segments joined by
    /// triangular weights, and denormalized.
    static func separatedStereo(
        left: [Float], right: [Float], rate: Double, separator: any VocalSeparator, shouldContinue: () -> Bool
    ) throws -> (left: [Float], right: [Float])? {
        guard validRate(rate), left.count == right.count else { throw MelodyExtractorError.badInput }
        // A sample that isn't a number is silence.
        var left = left.map(Numeric.finiteOrZero)
        var right = right.map(Numeric.finiteOrZero)
        if rate != VocalModel.sampleRate {
            guard let resampler = TapResampler(inputRate: rate, outputRate: VocalModel.sampleRate) else {
                throw MelodyExtractorError.resampler
            }
            left = resampler.convertAll(left)
            right = resampler.convertAll(right)
        }
        let n = left.count
        guard n > 0 else { return nil }

        var sum = 0.0
        var squares = 0.0
        for i in 0..<n {
            let mono = Double(left[i] + right[i]) / 2
            sum += mono
            squares += mono * mono
        }
        let mean = sum / Double(n)
        let std = max(0, squares / Double(n) - mean * mean).squareRoot()
        guard mean.isFinite, std.isFinite, std >= 1e-6 else { return nil }

        let meanF = Float(mean)
        let scale = Float(1 / std)
        for i in 0..<n {
            left[i] = (left[i] - meanF) * scale
            right[i] = (right[i] - meanF) * scale
        }

        let segment = VocalModel.segmentSamples
        let half = segment / 2
        let triangle = (0..<segment).map { j in Float(j < half ? j + 1 : segment - j) / Float(half) }
        var inputLeft = [Float](repeating: 0, count: segment)
        var inputRight = [Float](repeating: 0, count: segment)
        var vocalsLeft = [Float](repeating: 0, count: segment)
        var vocalsRight = [Float](repeating: 0, count: segment)
        var outLeft = [Float](repeating: 0, count: n)
        var outRight = [Float](repeating: 0, count: n)
        var weights = [Float](repeating: 0, count: n)

        // The last segment is the first one that reaches the end of the excerpt.
        var offset = 0
        while true {
            let used = min(segment, n - offset)
            for j in 0..<segment {
                inputLeft[j] = j < used ? left[offset + j] : 0
                inputRight[j] = j < used ? right[offset + j] : 0
            }
            guard shouldContinue() else { throw CancellationError() }
            try inputLeft.withUnsafeBufferPointer { inL in
                try inputRight.withUnsafeBufferPointer { inR in
                    try vocalsLeft.withUnsafeMutableBufferPointer { outL in
                        try vocalsRight.withUnsafeMutableBufferPointer { outR in
                            try separator.separate(left: inL, right: inR, vocalsLeft: outL, vocalsRight: outR)
                        }
                    }
                }
            }
            // A separator that answers with numbers that aren't would store a stretch of silence as learned.
            for j in 0..<used where !vocalsLeft[j].isFinite || !vocalsRight[j].isFinite {
                throw MelodyExtractorError.nonFiniteOutput
            }
            for j in 0..<used {
                let weight = triangle[j]
                outLeft[offset + j] += vocalsLeft[j] * weight
                outRight[offset + j] += vocalsRight[j] * weight
                weights[offset + j] += weight
            }
            if offset + segment >= n { break }
            offset += segmentStride
        }

        // A sample that overflowed in scaling back is silence.
        let std32 = Float(std)
        for i in 0..<n {
            let weight = max(weights[i], 1e-8)
            outLeft[i] = Numeric.finiteOrZero(outLeft[i] / weight * std32 + meanF)
            outRight[i] = Numeric.finiteOrZero(outRight[i] / weight * std32 + meanF)
        }
        return (outLeft, outRight)
    }

    /// RMVPE over a log-mel spectrogram (mel-major, `[m * T + t]`) in 128-frame windows that step 64 frames. Each
    /// window keeps its middle, so every frame is read with context on both sides except at the two ends. A frame
    /// is stored when its salience peak is above `MelodyLine.floor`.
    static func pitchFrames(logMel: [Float], pitch: RMVPEModel) throws -> [MelodyFrame?] {
        let windowFrames = RMVPEModel.melFrames
        let mels = MelFrontEnd.mels
        let frameCount = logMel.count / mels
        let silence = Float(log(Double(MelFrontEnd.clamp)))
        var result = [MelodyFrame?](repeating: nil, count: frameCount)
        var window = [Float](repeating: 0, count: mels * windowFrames)

        var start = 0
        while true {
            for m in 0..<mels {
                for t in 0..<windowFrames {
                    window[m * windowFrames + t] = start + t < frameCount ? logMel[m * frameCount + start + t] : silence
                }
            }
            let salience = try pitch.salience(logMel: window)
            let last = start + windowFrames >= frameCount
            let from = start == 0 ? 0 : 32
            let to = last ? frameCount - start : 96
            for t in from..<max(from, to) {
                let row = salience[(t * SalienceDecoder.bins)..<((t + 1) * SalienceDecoder.bins)]
                let peak = row.max() ?? 0
                guard Double(peak) > MelodyLine.floor else { continue }
                let hz = row.withUnsafeBufferPointer { SalienceDecoder.hz($0, threshold: MelodyLine.floor) }
                // A row the model filled with odd numbers has no pitch.
                guard let hz, hz.isFinite, hz > 0, peak.isFinite else { continue }
                let midi = SalienceDecoder.midi(hz: hz)
                guard midi.isFinite else { continue }
                result[start + t] = MelodyFrame(midi: midi, peak: Double(peak))
            }
            if last { break }
            start += windowFrames / 2
        }
        return result
    }
}

public enum MelodyExtractorError: Error, CustomStringConvertible {
    case resampler
    case badInput
    case nonFiniteOutput

    public var description: String {
        switch self {
        case .resampler: "couldn't build a sample-rate converter"
        case .badInput: "the audio's sample rate isn't usable, or its channels differ in length"
        case .nonFiniteOutput: "the vocal separator answered with numbers that aren't numbers"
        }
    }
}
