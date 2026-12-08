import AudioToolbox
import Foundation

@testable import HighnoteCore

/// A tone whose pitch follows `frequency(t)`, built by integrating the phase sample by sample.
/// `harmonics[k - 1]` is the amplitude of harmonic k.
func harmonicTone(frequency: (Double) -> Double, seconds: Double, rate: Double, harmonics: [Double]) -> [Float] {
    let count = Int(seconds * rate)
    var phase = 0.0
    var result = [Float](repeating: 0, count: count)
    for i in 0..<count {
        phase += 2 * Double.pi * frequency(Double(i) / rate) / rate
        var value = 0.0
        for (k, amplitude) in harmonics.enumerated() { value += amplitude * sin(Double(k + 1) * phase) }
        result[i] = Float(value)
    }
    return result
}

/// Amplitudes 1/k for harmonics 1...count.
func reciprocalHarmonics(_ count: Int) -> [Double] {
    (1...count).map { 1 / Double($0) }
}

/// xorshift64*, so noise is the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2_685_821_657_736_338_717
    }
}

func whiteNoise(count: Int, std: Double, seed: UInt64) -> [Float] {
    var generator = SeededGenerator(seed: seed)
    return (0..<count).map { _ in
        let u1 = Double.random(in: Double.leastNonzeroMagnitude..<1, using: &generator)
        let u2 = Double.random(in: 0..<1, using: &generator)
        return Float(std * (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2))
    }
}

func centsBetween(_ a: Double, _ b: Double) -> Double {
    1200 * log2(a / b)
}

/// Writes interleaved stereo frames into a stereo ring as one chunk.
func writeInterleaved(_ ring: SampleRing, _ interleaved: [Float], hostTime: Double) {
    var samples = interleaved
    samples.withUnsafeMutableBytes { bytes in
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(list.unsafeMutablePointer) }
        list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
        ring.writeStereo(list.unsafePointer, hostTime: hostTime)
    }
}
