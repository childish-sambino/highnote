import Foundation
import Testing

@testable import HighnoteCore

@Suite struct SalienceDecoderTests {
    @Test func decodesLikeReference() throws {
        let salience = try Fixture.floats("salience.f32")
        #expect(salience.count == 128 * 360)

        for (threshold, name) in [(0.03, "decoded_030.f64"), (0.05, "decoded_050.f64")] {
            let expected = try Fixture.doubles(name)
            for row in 0..<128 {
                let actual = salience[(row * 360)..<((row + 1) * 360)].withUnsafeBufferPointer {
                    SalienceDecoder.hz($0, threshold: threshold)
                }
                let reference = expected[row]
                if reference == 0 {
                    #expect(actual == nil, "row \(row) at \(threshold) should be unvoiced")
                } else if let actual {
                    let cents = 1200 * log2(actual / reference)
                    #expect(abs(cents) <= 0.01, "row \(row) at \(threshold) is \(cents) cents off")
                } else {
                    Issue.record("row \(row) at \(threshold) should be voiced")
                }
            }
        }
    }
}
