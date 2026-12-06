import AVFoundation
import CoreAudio
import Foundation

// Records what one app is playing to a WAV file through a Core Audio process tap.
// usage: highnote-tap [--muted] <out.wav> [seconds] [bundle id]
// --muted silences the app's own output while the tap is recording.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func check(_ status: OSStatus, _ what: String) {
    if status != noErr { fail("\(what) failed with status \(status)") }
}

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)

func stringProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var value: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
}

func uint32Property(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<UInt32>.size)
    var value: UInt32 = 0
    guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
    return value
}

func processObjects() -> [AudioObjectID] {
    var addr = address(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    check(AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size), "reading the process list size")
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    check(AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &ids), "reading the process list")
    return ids
}

setvbuf(stdout, nil, _IOLBF, 0)

let muted = CommandLine.arguments.contains("--muted")
let arguments = CommandLine.arguments.filter { $0 != "--muted" }
guard arguments.count >= 2 else { fail("usage: highnote-tap [--muted] <out.wav> [seconds] [bundle id]") }
let outURL = URL(fileURLWithPath: arguments[1])
let seconds = arguments.count > 2 ? (Double(arguments[2]) ?? 10) : 10
let bundleID = arguments.count > 3 ? arguments[3] : "com.apple.Music"

let matches = processObjects().filter { stringProperty($0, kAudioProcessPropertyBundleID) == bundleID }
guard !matches.isEmpty else { fail("\(bundleID) has no audio process; is it running?") }
for object in matches {
    let playing = uint32Property(object, kAudioProcessPropertyIsRunningOutput) == 1
    print("process object \(object) for \(bundleID), playing: \(playing)")
}

let description = CATapDescription(stereoMixdownOfProcesses: matches)
description.uuid = UUID()
description.muteBehavior = muted ? .mutedWhenTapped : .unmuted

var tapID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateProcessTap(description, &tapID), "creating the tap")

var streamDescription = AudioStreamBasicDescription()
var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
var formatAddress = address(kAudioTapPropertyFormat)
check(
    AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &formatSize, &streamDescription),
    "reading the tap format")
guard let format = AVAudioFormat(streamDescription: &streamDescription) else { fail("tap format is unusable") }
print("tap format: \(format.sampleRate) Hz, \(format.channelCount) channels, interleaved: \(format.isInterleaved)")

var outputAddress = address(kAudioHardwarePropertyDefaultSystemOutputDevice)
var outputDevice = AudioDeviceID(kAudioObjectUnknown)
var outputSize = UInt32(MemoryLayout<AudioDeviceID>.size)
check(
    AudioObjectGetPropertyData(systemObject, &outputAddress, 0, nil, &outputSize, &outputDevice),
    "finding the output device")
guard let outputUID = stringProperty(outputDevice, kAudioDevicePropertyDeviceUID) else {
    fail("output device has no UID")
}

// A tap delivers audio only through an aggregate device that lists it.
let aggregate: [String: Any] = [
    kAudioAggregateDeviceNameKey: "highnote-tap",
    kAudioAggregateDeviceUIDKey: UUID().uuidString,
    kAudioAggregateDeviceMainSubDeviceKey: outputUID,
    kAudioAggregateDeviceIsPrivateKey: true,
    kAudioAggregateDeviceIsStackedKey: false,
    kAudioAggregateDeviceTapAutoStartKey: true,
    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
    kAudioAggregateDeviceTapListKey: [
        [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]
    ],
]
var aggregateID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "creating the aggregate device")

let file: AVAudioFile
do {
    file = try AVAudioFile(
        forWriting: outURL,
        settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ],
        commonFormat: .pcmFormatFloat32,
        interleaved: format.isInterleaved)
} catch {
    fail("opening \(outURL.path) failed: \(error)")
}

var peak: Float = 0
var frames: AVAudioFramePosition = 0
var writeError: Error?
let queue = DispatchQueue(label: "highnote-tap.io")

var procID: AudioDeviceIOProcID?
check(
    AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
        guard
            let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
            let channels = buffer.floatChannelData
        else { return }
        let samples = Int(buffer.frameLength) * buffer.stride
        for index in 0..<samples { peak = max(peak, abs(channels[0][index])) }
        frames += AVAudioFramePosition(buffer.frameLength)
        do { try file.write(from: buffer) } catch { writeError = error }
    }, "creating the IO proc")
check(AudioDeviceStart(aggregateID, procID), "starting the device")

// The device only cycles while the tapped app is playing, so a paused app delivers no buffers at all.
print("recording \(seconds) s to \(outURL.path)")
RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))

check(AudioDeviceStop(aggregateID, procID), "stopping the device")
if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
AudioHardwareDestroyAggregateDevice(aggregateID)
AudioHardwareDestroyProcessTap(tapID)

queue.sync {
    // The WAV header is only written when the file closes.
    file.close()
    if let writeError { fail("writing failed: \(writeError)") }
    print("captured \(Double(frames) / format.sampleRate) s, peak \(peak)")
    if frames == 0 { fail("no audio arrived: \(bundleID) wasn't playing") }
    if peak == 0 { fail("every sample is zero: audio capture permission is probably missing") }
}
