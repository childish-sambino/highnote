import Testing

@testable import HighnoteCore

@Suite struct MelFrontEndTests {
    @Test func filterbankMatchesLibrosa() throws {
        let expected = try Fixture.floats("mel_filterbank.f32")
        let actual = MelFrontEnd().filterbank
        #expect(actual.count == expected.count)
        let worst = zip(actual, expected).map { abs($0 - $1) }.max() ?? .infinity
        #expect(worst <= 1e-6, "worst filterbank difference \(worst)")
    }

    @Test func logMelMatchesReference() throws {
        let signal = try Fixture.floats("signal.f32")
        let expected = try Fixture.floats("log_mel.f32")
        let actual = MelFrontEnd().logMel(signal[...])
        #expect(actual.count == 128 * 128)
        guard actual.count == expected.count else { return }

        var worst: Float = 0
        var worstAt = 0
        for i in 0..<actual.count where abs(actual[i] - expected[i]) > worst {
            worst = abs(actual[i] - expected[i])
            worstAt = i
        }
        #expect(worst <= 2e-3, "worst difference \(worst) at mel \(worstAt / 128), frame \(worstAt % 128)")
    }
}
