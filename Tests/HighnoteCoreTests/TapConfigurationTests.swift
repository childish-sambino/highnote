import AudioToolbox
import CoreAudio
import Foundation
import Testing

@testable import HighnoteCore

@Suite struct TapConfigurationTests {
    @Test func aSilentListensTapIsPrivateAndMutesOnlyWhileItIsRead() {
        let muted = ProcessTap.makeDescription(processes: [], muted: true)
        #expect(muted.muteBehavior == .mutedWhenTapped)
        #expect(muted.isPrivate)
        #expect(muted.isMixdown)

        // A take's tap never mutes anything.
        let take = ProcessTap.makeDescription(processes: [], muted: false)
        #expect(take.muteBehavior == .unmuted)
        #expect(take.isPrivate)
        #expect(take.uuid != muted.uuid)
    }

    @Test func theIOBlockWritesTheMixAndTheStereoAudioIntoTheirRings() throws {
        let mono = SampleRing(capacity: 4_800, sampleRate: 48_000)
        let stereo = SampleRing(capacity: 4_800, sampleRate: 48_000, channels: 2)
        let block = TargetTracker.makeIOBlock(ring: mono, stereo: stereo)
        let frames = 480
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            interleaved[2 * i] = 0.5
            interleaved[2 * i + 1] = -0.25
        }
        var time = AudioTimeStamp()
        time.mFlags = .hostTimeValid
        time.mHostTime = 24_000_000
        interleaved.withUnsafeMutableBytes { bytes in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            block(list.unsafePointer, &time)
        }

        let mixed = try #require(mono.read(after: 0))
        #expect(mixed.samples.count == frames && mixed.samples.allSatisfy { abs($0 - 0.125) < 1e-6 })
        let both = try #require(stereo.read(after: 0))
        #expect(both.channels == 2 && both.samples.count == frames * 2)
        #expect(both.samples[0] == 0.5 && both.samples[1] == -0.25)
        // Both rings stamp the same host time.
        #expect(both.hostTime(ofIndex: 0) == mixed.hostTime(ofIndex: 0))
    }
}

/// Creates a muted tap on Music's audio process and asks the system what it made, then destroys it. No aggregate
/// device is built, so nothing reads the tap, which is when muting would start: Music's sound isn't touched, and
/// nothing is recorded. It is opt-in because it needs Music running and the System Audio Recording permission:
/// `HIGHNOTE_LIVE_TAP=1 swift test --filter LiveTapConfigurationTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HIGHNOTE_LIVE_TAP"] == "1"))
struct LiveTapConfigurationTests {
    @Test func theSystemReportsAPrivateTapThatMutesWhileItIsRead() throws {
        let processes = ProcessTap.processObjects(bundleID: "com.apple.Music")
        try #require(!processes.isEmpty, "Music has no audio process")

        let muted = try ProcessTap(processes: processes, muted: true)
        #expect(muted.configuration == ProcessTap.Configuration(muteBehavior: 2, isPrivate: true))
        muted.stop()

        let unmuted = try ProcessTap(processes: processes, muted: false)
        #expect(unmuted.configuration == ProcessTap.Configuration(muteBehavior: 0, isPrivate: true))
        unmuted.stop()
    }
}
