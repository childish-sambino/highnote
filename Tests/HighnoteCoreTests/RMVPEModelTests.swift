import Foundation
import Testing

@testable import HighnoteCore

@Suite(.enabled(if: FileManager.default.fileExists(atPath: RMVPEModel.installedURL.path)))
struct RMVPEModelTests {
    @Test func matchesOnnxOnTheFixtureSignal() throws {
        let signal = try Fixture.floats("signal.f32")
        let expected = try Fixture.floats("onnx_salience.f32")
        let model = try RMVPEModel()
        let logMel = MelFrontEnd().logMel(signal[...])
        let actual = try model.salience(logMel: logMel)
        #expect(actual.count == expected.count)

        let worst = zip(actual, expected).map { abs($0 - $1) }.max() ?? .infinity
        #expect(worst <= 0.03, "worst salience difference \(worst)")

        for row in 0..<128 {
            let range = (row * 360)..<((row + 1) * 360)
            guard expected[range].max()! > 0.1 else { continue }
            let hz = { (values: [Float]) in
                values[range].withUnsafeBufferPointer { SalienceDecoder.hz($0, threshold: 0.03) }
            }
            guard let a = hz(actual), let b = hz(expected) else {
                Issue.record("row \(row) is voiced in the ONNX output but not in Core ML, or the reverse")
                continue
            }
            #expect(abs(1200 * log2(a / b)) <= 10, "row \(row) differs by \(1200 * log2(a / b)) cents")
        }

        var milliseconds: [Double] = []
        for _ in 0..<20 {
            let started = DispatchTime.now().uptimeNanoseconds
            _ = try model.salience(logMel: logMel)
            milliseconds.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6)
        }
        print("median Core ML prediction: \(milliseconds.sorted()[10]) ms")
    }
}
