import Foundation
import Testing

@testable import HighnoteCore

@Suite(.enabled(if: FileManager.default.fileExists(atPath: VocalModelPin.installedURL.path)))
struct VocalModelTests {
    private func separate(_ model: VocalModel) throws -> (left: [Float], right: [Float]) {
        let count = VocalModel.segmentSamples
        let tone = harmonicTone(frequency: { _ in 440 }, seconds: Double(count) / 44_100, rate: 44_100, harmonics: [1, 0.5])
        let input = Array(tone.prefix(count)) + [Float](repeating: 0, count: max(0, count - tone.count))
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        try input.withUnsafeBufferPointer { mix in
            try left.withUnsafeMutableBufferPointer { outLeft in
                try right.withUnsafeMutableBufferPointer { outRight in
                    try model.separate(left: mix, right: mix, vocalsLeft: outLeft, vocalsRight: outRight)
                }
            }
        }
        return (left, right)
    }

    @Test func aSegmentComesBackFromTheModelAndItCanBeReleasedAndLoadedAgain() throws {
        let model = try VocalModel()
        let first = try separate(model)
        #expect(first.left.allSatisfy { $0.isFinite } && first.right.allSatisfy { $0.isFinite })
        #expect(first.left.contains { abs($0) > 1e-4 }, "the vocal channels aren't all silent")

        model.release()
        #expect(!model.isLoaded)
        #expect(throws: VocalModelError.released) { try separate(model) }

        try model.reload()
        let again = try separate(model)
        #expect(model.isLoaded && again.left.count == VocalModel.segmentSamples)
    }
}

/// A model that loads but can't answer is not left half loaded.
@Suite(.enabled(if: FileManager.default.fileExists(atPath: RMVPEModel.installedURL.path)))
struct VocalModelWarmUpTests {
    @Test func aModelWhoseWarmUpFailsIsNotLeftLoaded() {
        // The pitch model loads, but has no input named `mix`, so the warm-up prediction throws.
        let model = VocalModel(deferringLoadOf: RMVPEModel.installedURL)
        #expect(!model.isLoaded)
        #expect(throws: (any Error).self) { try model.reload() }
        #expect(!model.isLoaded)
        #expect(throws: VocalModelError.released) {
            var quiet = [Float](repeating: 0, count: VocalModel.segmentSamples)
            try quiet.withUnsafeMutableBufferPointer { out in
                try [Float](repeating: 0, count: VocalModel.segmentSamples).withUnsafeBufferPointer { input in
                    try model.separate(left: input, right: input, vocalsLeft: out, vocalsRight: out)
                }
            }
        }
    }
}
