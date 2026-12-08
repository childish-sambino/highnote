import Foundation
import Testing

@testable import HighnoteCore

@Suite struct PaletteTests {
    @Test func everyPairMeetsItsMinimum() {
        for pair in Palette.pairs {
            #expect(pair.ratio >= pair.minimum, "\(pair.name) is \(pair.ratio), under \(pair.minimum)")
        }
        // The formula itself: these two ratios were computed apart from the code.
        #expect(abs(RGB.contrast(Palette.paper, Palette.ink) - 13.72) < 0.01)
        #expect(abs(RGB.contrast(Palette.melody, Palette.ink) - 4.83) < 0.01)
    }
}
