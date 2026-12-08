import CoreML
import Foundation

/// Separates the vocal from a stereo mix, one fixed-length segment at a time.
public protocol VocalSeparator: AnyObject {
    /// Each buffer is exactly `VocalModel.segmentSamples` long. The input is normalized 44.1 kHz stereo and the
    /// output is the vocal in the same form.
    func separate(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        vocalsLeft: UnsafeMutableBufferPointer<Float>, vocalsRight: UnsafeMutableBufferPointer<Float>
    ) throws

    /// Lets go of whatever the separator holds in memory. A separator that holds nothing needs no change.
    func release()
}

extension VocalSeparator {
    public func release() {}
}

/// Where the vocal model comes from and where it is installed.
///
/// Source: the Core ML conversion of Meta's HTDemucs at https://huggingface.co/slaughters85j/htdemucs-coreml,
/// commit a914c0702e346a969b1099991f93b3fceb1d38fd, file `htdemucs.mlpackage.zip`. The model card says MIT, derived
/// from Meta's MIT-licensed HTDemucs (https://github.com/facebookresearch/demucs). A Core ML package is a graph and
/// its weights, so it can't run code.
///
/// The zip holds three files, which the installer checks by layout and by the weights' size:
/// - `htdemucs.mlpackage/Manifest.json`, SHA-256 starting 5454ab98
/// - `htdemucs.mlpackage/Data/com.apple.CoreML/model.mlmodel`, SHA-256 starting b6a93ae7
/// - `htdemucs.mlpackage/Data/com.apple.CoreML/weights/weight.bin`, SHA-256 starting c9380b22
public enum VocalModelPin {
    // The scheme and host are fixed, so the force unwrap can't fail.
    public static let url = URL(
        string:
            "https://huggingface.co/slaughters85j/htdemucs-coreml/resolve/a914c0702e346a969b1099991f93b3fceb1d38fd/htdemucs.mlpackage.zip"
    )!
    public static let size: Int64 = 287_214_824
    public static let sha256 = "753276a6bfe2013cf3b03ab33fd038cb6138e0d933ce985724d7cf385df66a98"
    public static let weightBytes: Int64 = 423_198_848
    public static let installName = "htdemucs-a914c07.mlmodelc"
    public static let partName = "htdemucs-a914c07.zip.part"

    /// The folder that holds every installed model.
    public static var directory: URL { RMVPEModel.installedURL.deletingLastPathComponent() }

    public static var installedURL: URL {
        directory.appending(path: installName, directoryHint: .isDirectory)
    }
}

/// The compiled HTDemucs model, at a fixed `[1, 2, 343980]` input named `mix` and a `[1, 8, 343980]` output
/// named `sources`. The output holds four stereo stems, and the vocals are channels 6 and 7.
public final class VocalModel: VocalSeparator {
    public static let segmentSamples = 343_980
    public static let sampleRate = 44_100.0

    private static let vocalChannels = (left: 6, right: 7)

    private let url: URL
    private let configuration: MLModelConfiguration
    private var model: MLModel?
    private var input: MLMultiArray?

    /// Loads the model and runs it once on silence, so Core ML's first-use work happens here.
    public convenience init(url: URL = VocalModelPin.installedURL, computeUnits: MLComputeUnits = .all) throws {
        self.init(deferringLoadOf: url, computeUnits: computeUnits)
        try load()
    }

    /// A model that holds nothing yet. `reload` loads it.
    init(deferringLoadOf url: URL, computeUnits: MLComputeUnits = .all) {
        self.url = url
        configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
    }

    /// Lets go of the Core ML model and its buffers, which is most of the memory the separator takes. Calls to
    /// `separate` throw `released` until `reload` loads it again.
    ///
    /// The model has no locking of its own. `release`, `reload`, and `separate` must all run on the one queue or
    /// actor that owns it, never at the same time.
    public func release() {
        model = nil
        input = nil
    }

    public var isLoaded: Bool { model != nil }

    /// Loads the model again after `release`, which takes a second or two. It does nothing when it is loaded.
    public func reload() throws {
        if !isLoaded { try load() }
    }

    /// The model counts as loaded only once its warm-up has run, so a model that can't answer isn't left half loaded.
    private func load() throws {
        let loaded = try MLModel(contentsOf: url, configuration: configuration)
        let mix = try MLMultiArray(shape: [1, 2, NSNumber(value: Self.segmentSamples)], dataType: .float32)
        model = loaded
        input = mix
        let silence = [Float](repeating: 0, count: Self.segmentSamples)
        var vocalsLeft = silence
        var vocalsRight = silence
        do {
            try silence.withUnsafeBufferPointer { quiet in
                try vocalsLeft.withUnsafeMutableBufferPointer { left in
                    try vocalsRight.withUnsafeMutableBufferPointer { right in
                        try separate(left: quiet, right: quiet, vocalsLeft: left, vocalsRight: right)
                    }
                }
            }
        } catch {
            release()
            throw error
        }
    }

    public func separate(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        vocalsLeft: UnsafeMutableBufferPointer<Float>, vocalsRight: UnsafeMutableBufferPointer<Float>
    ) throws {
        let count = Self.segmentSamples
        precondition(
            left.count == count && right.count == count && vocalsLeft.count == count && vocalsRight.count == count)
        guard let model, let input else { throw VocalModelError.released }
        // The array may pad its rows, so its room is its first stride times its first dimension.
        let elements = input.shape[0].intValue * input.strides[0].intValue
        try input.withUnsafeMutableBufferPointer(ofType: Float.self) { pointer, strides in
            // The last element written is the second channel's last sample.
            guard strides.count == 3, strides[1] > 0, strides[2] > 0, strides[1] + (count - 1) * strides[2] < elements
            else { throw VocalModelError.unexpectedOutput }
            for i in 0..<count {
                pointer[i * strides[2]] = left[i]
                pointer[strides[1] + i * strides[2]] = right[i]
            }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["mix": input])
        let output = try model.prediction(from: features)
        guard let sources = output.featureValue(for: "sources")?.multiArrayValue else {
            throw VocalModelError.missingOutput
        }
        guard sources.dataType == .float32, sources.shape.count == 3, sources.shape[1].intValue == 8,
            sources.shape[2].intValue == count
        else { throw VocalModelError.unexpectedOutput }
        let strides = sources.strides.map(\.intValue)
        guard strides.count == 3, strides[1] > 0, strides[2] > 0,
            strides[0] > 0,
            Self.vocalChannels.right * strides[1] + (count - 1) * strides[2] < sources.shape[0].intValue * strides[0]
        else { throw VocalModelError.unexpectedOutput }
        sources.withUnsafeBufferPointer(ofType: Float.self) { pointer in
            for i in 0..<count {
                vocalsLeft[i] = pointer[Self.vocalChannels.left * strides[1] + i * strides[2]]
                vocalsRight[i] = pointer[Self.vocalChannels.right * strides[1] + i * strides[2]]
            }
        }
    }
}

public enum VocalModelError: Error, CustomStringConvertible {
    case missingOutput
    case unexpectedOutput
    case released

    public var description: String {
        switch self {
        case .missingOutput: "the vocal model returned no sources output"
        case .unexpectedOutput: "the vocal model's input or output isn't laid out as one segment of Float32 channels"
        case .released: "the vocal model was released"
        }
    }
}
