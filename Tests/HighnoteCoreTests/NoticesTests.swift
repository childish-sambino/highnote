import Foundation
import Testing

@testable import HighnoteCore

@Suite struct NoticesTests {
    private static func list(
        problem: TakeProblem? = nil, usesLiveLine: Bool = false, silence: Bool = false, speakers: Bool = false,
        tapError: String? = nil, mic: String? = nil, pitchModel: String? = nil, vocal: VocalModelStatus = .ready
    ) -> [Notice] {
        Notices.list(
            problem: problem, usesLiveLine: usesLiveLine, showsSilenceWarning: silence, playsIntoTheRoom: speakers,
            outputName: "Placeholder Speakers", tapError: tapError, micNotice: mic, pitchModelNotice: pitchModel,
            vocalModel: vocal)
    }

    @Test func orderAndNoRepeats() {
        let silent = Self.list(problem: .noMusicAudio, silence: true)
        #expect(silent.map(\.kind) == [.problem])

        let mic = Self.list(problem: .micUnavailable("No access."), mic: "Microphone access denied.")
        #expect(mic.map(\.kind) == [.problem])

        let model = Self.list(problem: .modelNotReady("Missing."), pitchModel: "Model missing.")
        #expect(model.map(\.kind) == [.problem])

        let everything = Self.list(
            problem: .noSong, usesLiveLine: true, silence: true, speakers: true, tapError: "Tap failed.",
            mic: "Microphone access denied.", pitchModel: "Model missing.", vocal: .downloading(received: 1))
        #expect(
            everything.map(\.kind) == [.problem, .headphones, .mic, .silence, .tapError, .pitchModel, .vocalModel, .liveLine])
        #expect(Set(everything.map(\.text)).count == everything.count)

        // A problem already says the live-line sentence.
        #expect(Self.list(problem: .vocalModelNotReady, usesLiveLine: true).map(\.kind) == [.problem])
        #expect(Self.list().isEmpty)
        #expect(Self.list(vocal: .missing).isEmpty)
    }

    @Test func downloadProgressIsTheShareOfTheModel() {
        let half = Self.list(vocal: .downloading(received: VocalModelPin.size / 2))
        #expect(half.count == 1)
        #expect(abs((half[0].progress ?? -1) - 0.5) < 1e-6)
        #expect(Self.list(vocal: .installing)[0].progress == nil)
        #expect(Self.list(vocal: .downloading(received: VocalModelPin.size * 2))[0].progress == 1)
    }
}
