import AVFoundation
import CoreAudio
import Foundation
import HighnoteCore

// Records what one app is playing to a WAV file through a Core Audio process tap.
// usage: highnote-tap [--muted] <out.wav> [seconds] [bundle id]
// --muted silences the app's own output while the tap is recording.

/// An error as its domain and code. The full text of a file error carries the path, which is under the user's home folder.
func describe(_ error: any Error) -> String {
    let nsError = error as NSError
    return "\(nsError.domain) \(nsError.code)"
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

setvbuf(stdout, nil, _IOLBF, 0)

let muted = CommandLine.arguments.contains("--muted")
let arguments = CommandLine.arguments.filter { $0 != "--muted" }
guard arguments.count >= 2 else { fail("usage: highnote-tap [--muted] <out.wav> [seconds] [bundle id]") }
let outURL = URL(fileURLWithPath: arguments[1])
let seconds = arguments.count > 2 ? (Double(arguments[2]) ?? 10) : 10
let bundleID = arguments.count > 3 ? arguments[3] : "com.apple.Music"

let matches = ProcessTap.processObjects(bundleID: bundleID)
guard !matches.isEmpty else { fail("\(bundleID) has no audio process; is it running?") }
for object in matches {
    let playing = AudioDevices.uint32Property(object, kAudioProcessPropertyIsRunningOutput) == 1
    print("process object \(object) for \(bundleID), playing: \(playing)")
}

let tap: ProcessTap
do {
    tap = try ProcessTap(processes: matches, muted: muted)
} catch {
    fail(describe(error))
}
var format = tap.format
print("tap format: \(format.sampleRate) Hz, \(format.channelCount) channels, interleaved: \(format.isInterleaved)")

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
    tap.stop()
    fail("opening the output file failed: \(describe(error))")
}

var peak: Float = 0
var frames: AVAudioFramePosition = 0
var writeError: Error?
let queue = DispatchQueue(label: "highnote-tap.io")

do {
    try tap.start(aggregateName: "highnote-tap", queue: queue) { input, _ in
        guard
            let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
            let channels = buffer.floatChannelData
        else { return }
        let samples = Int(buffer.frameLength) * buffer.stride
        for index in 0..<samples { peak = max(peak, abs(channels[0][index])) }
        frames += AVAudioFramePosition(buffer.frameLength)
        do { try file.write(from: buffer) } catch { writeError = error }
    }
} catch {
    fail(describe(error))
}

// The device only cycles while the tapped app is playing, so a paused app delivers no buffers at all.
print("recording \(seconds) s")
RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))

tap.stop()

queue.sync {
    // The WAV header is only written when the file closes.
    file.close()
    if let writeError { fail("writing failed: \(describe(writeError))") }
    print("captured \(Double(frames) / format.sampleRate) s, peak \(peak)")
    if frames == 0 { fail("no audio arrived: \(bundleID) wasn't playing") }
    if peak == 0 { fail("every sample is zero: audio capture permission is probably missing") }
}
