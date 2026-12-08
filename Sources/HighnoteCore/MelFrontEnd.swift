import Accelerate
import Foundation

/// RMVPE's log-mel front end at 16 kHz. `scripts/reference.py` is the spec this matches.
public final class MelFrontEnd {
    public static let rate = 16_000
    public static let fftSize = 1024
    public static let fftBins = fftSize / 2 + 1
    public static let hop = 160
    public static let mels = 128
    public static let clamp: Float = 1e-5

    /// 128 × 513, row-major.
    public let filterbank: [Float]
    private let window: [Float]
    private let dft: vDSP.DiscreteFourierTransform<Float>

    public init() {
        filterbank = Self.makeFilterbank()
        window = (0..<Self.fftSize).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.fftSize))) }
        // Complex-to-complex is unscaled, so the magnitudes need no packing or factor-of-2 handling.
        dft = try! vDSP.DiscreteFourierTransform<Float>(
            count: Self.fftSize, direction: .forward, transformType: .complexComplex, ofType: Float.self)
    }

    static func makeFilterbank() -> [Float] {
        func hzToMel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        func melToHz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }

        let fftFreq = (0..<fftBins).map { Double($0) * Double(rate) / Double(fftSize) }
        let low = hzToMel(30)
        let high = hzToMel(8000)
        let melPoints = (0...(mels + 1)).map { melToHz(low + Double($0) * (high - low) / Double(mels + 1)) }

        var result = [Float](repeating: 0, count: mels * fftBins)
        for m in 0..<mels {
            let rise = melPoints[m + 1] - melPoints[m]
            let fall = melPoints[m + 2] - melPoints[m + 1]
            let scale = 2 / (melPoints[m + 2] - melPoints[m])
            for k in 0..<fftBins {
                let lower = (fftFreq[k] - melPoints[m]) / rise
                let upper = (melPoints[m + 2] - fftFreq[k]) / fall
                result[m * fftBins + k] = Float(max(0, min(lower, upper)) * scale)
            }
        }
        return result
    }

    /// The log-mel spectrogram of `samples`, mel-major: `[m * frames + t]` with `frames = 1 + count / 160`.
    /// That is the model's `[1, 128, T]` layout.
    public func logMel(_ samples: ArraySlice<Float>) -> [Float] {
        let count = samples.count
        precondition(count > Self.fftSize / 2, "reflect padding needs more than \(Self.fftSize / 2) samples")
        let x = Array(samples)
        let frames = 1 + count / Self.hop
        let half = Self.fftSize / 2

        // Reflect padding without repeating the edge sample, as numpy does.
        var padded = [Float](repeating: 0, count: count + 2 * half)
        for p in 0..<padded.count {
            var j = p - half
            if j < 0 { j = -j }
            if j >= count { j = 2 * (count - 1) - j }
            padded[p] = x[j]
        }

        var magnitudes = [Float](repeating: 0, count: Self.fftBins * frames)
        var frame = [Float](repeating: 0, count: Self.fftSize)
        let zeros = [Float](repeating: 0, count: Self.fftSize)
        for t in 0..<frames {
            let start = t * Self.hop
            for n in 0..<Self.fftSize { frame[n] = padded[start + n] * window[n] }
            let spectrum = dft.transform(real: frame, imaginary: zeros)
            for k in 0..<Self.fftBins {
                let re = spectrum.real[k]
                let im = spectrum.imaginary[k]
                magnitudes[k * frames + t] = (re * re + im * im).squareRoot()
            }
        }

        var mel = [Float](repeating: 0, count: Self.mels * frames)
        vDSP_mmul(
            filterbank, 1, magnitudes, 1, &mel, 1, vDSP_Length(Self.mels), vDSP_Length(frames),
            vDSP_Length(Self.fftBins))
        for i in 0..<mel.count { mel[i] = max(mel[i], Self.clamp) }
        return vForce.log(mel)
    }
}
