import CoreML
import Foundation

/// The compiled RMVPE model, at a fixed `[1, 128, 128]` input and `[1, 128, 360]` output.
public final class RMVPEModel {
    public static var installedURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Highnote", directoryHint: .isDirectory)
            .appending(path: "Models", directoryHint: .isDirectory)
            .appending(path: "rmvpe.mlmodelc", directoryHint: .isDirectory)
    }

    public static let melFrames = 128

    private let model: MLModel
    private let input: MLMultiArray

    public init(url: URL = RMVPEModel.installedURL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try MLModel(contentsOf: url, configuration: configuration)
        input = try MLMultiArray(shape: [1, 128, 128], dataType: .float32)
        _ = try salience(logMel: [Float](repeating: 0, count: 128 * 128))
    }

    /// Salience for a log-mel input laid out mel-major (`[m * 128 + t]`). The result is 128 × 360, frame-major.
    public func salience(logMel: [Float]) throws -> [Float] {
        precondition(logMel.count == 128 * 128)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { pointer, strides in
            for m in 0..<128 {
                for t in 0..<128 {
                    pointer[m * strides[1] + t * strides[2]] = logMel[m * 128 + t]
                }
            }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["input": input])
        let output = try model.prediction(from: features)
        guard let array = output.featureValue(for: "salience")?.multiArrayValue else {
            throw RMVPEModelError.missingOutput
        }
        return MLShapedArray<Float>(converting: array).scalars
    }
}

public enum RMVPEModelError: Error, CustomStringConvertible {
    case missingOutput

    public var description: String {
        switch self {
        case .missingOutput: "the model returned no salience output"
        }
    }
}
