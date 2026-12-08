import AVFoundation
import Foundation

/// Converts mono Float32 audio to 16 kHz, or to another rate, keeping the converter's state between calls so a
/// stream can be fed in pieces.
public final class TapResampler {
    public static let outputRate = 16_000.0

    private final class Feed: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
    }

    private let inputRate: Double
    private let targetRate: Double
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    /// Nil for a rate that isn't a number, or is under 1 kHz or over 1 MHz.
    public init?(inputRate: Double, outputRate: Double = TapResampler.outputRate) {
        let rates = 1_000.0...1_000_000.0
        guard rates.contains(inputRate), rates.contains(outputRate),
            let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false),
            let output = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: input, to: output)
        else { return nil }
        self.inputRate = inputRate
        targetRate = outputRate
        inputFormat = input
        outputFormat = output
        self.converter = converter
        converter.primeMethod = .normal
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
    }

    public func convert(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty, samples.count < Int(UInt32.max) / 2,
            let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = input.floatChannelData?[0]
        else { return [] }
        // A sample that isn't a number would spread through the converter's filter, so it becomes silence.
        samples.withUnsafeBufferPointer { source in
            for i in 0..<source.count { channel[i] = Numeric.finiteOrZero(source[i]) }
        }
        input.frameLength = AVAudioFrameCount(samples.count)

        guard let wanted = Numeric.int(Double(samples.count) * targetRate / inputRate, .up),
            wanted < Int(UInt32.max) - 256
        else { return [] }
        let capacity = AVAudioFrameCount(wanted + 256)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return [] }

        let feed = Feed()
        feed.buffer = input
        var result: [Float] = []
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if let buffer = feed.buffer {
                    feed.buffer = nil
                    inputStatus.pointee = .haveData
                    return buffer
                }
                inputStatus.pointee = .noDataNow
                return nil
            }
            if let data = output.floatChannelData?[0], output.frameLength > 0 {
                result.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
            }
            if status != .haveData { break }
        }
        return result
    }

    /// Converts one whole recording from the start, with the same number of samples out as the rate ratio gives
    /// and the first output sample at the first input sample's time. Zeros of a tenth of a second push the
    /// converter's tail out, and the extra output is cut.
    public func convertAll(_ samples: [Float]) -> [Float] {
        converter.reset()
        let flushed = convert(samples + [Float](repeating: 0, count: Int(inputRate / 10)))
        let count = Int((Double(samples.count) * targetRate / inputRate).rounded())
        return Array(flushed.prefix(count))
    }

    public func reset() {
        converter.reset()
    }
}
