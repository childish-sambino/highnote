import AVFoundation
import CoreML
import Foundation
import HighnoteCore

// Reads an audio file's melody the way the app learns a song: the file goes into a `TapCapture`, is cut into
// excerpts, and each excerpt's vocal is separated with HTDemucs and read with RMVPE. Prints one `seconds,midi,peak`
// line per 10 ms frame. The midi is empty unless the peak is above the threshold, and both are empty where there is
// no frame. A summary with times and counts goes to stderr. Nothing is written to disk but the model download.
//
// usage: highnote-melody [--download] [--threshold T] [--units all|gpu|cpu] [--memory] <audio file>
// `--memory` prints the process's memory footprint to stderr after the load, after the work, and after the
// separator is released.

func fail(_ message: String, status: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

func note(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

var download = false
var reportMemory = false
var threshold = MelodyLine.threshold
var units = MLComputeUnits.all
var path: String?
var rest = CommandLine.arguments.dropFirst()
while let argument = rest.popFirst() {
    switch argument {
    case "--download":
        download = true
    case "--threshold":
        guard let text = rest.popFirst(), let value = Double(text), value.isFinite, (0.03...0.9).contains(value) else {
            fail("--threshold needs a number from 0.03 to 0.9")
        }
        threshold = value
    case "--memory":
        reportMemory = true
    case "--units":
        switch rest.popFirst() {
        case "all": units = .all
        case "gpu": units = .cpuAndGPU
        case "cpu": units = .cpuOnly
        default: fail("--units needs all, gpu, or cpu")
        }
    default:
        guard path == nil, !argument.hasPrefix("--") else { fail("usage: highnote-melody [--download] [--threshold T] [--units all|gpu|cpu] [--memory] <audio file>") }
        path = argument
    }
}
guard let path else { fail("usage: highnote-melody [--download] [--threshold T] [--units all|gpu|cpu] [--memory] <audio file>") }

guard FileManager.default.fileExists(atPath: RMVPEModel.installedURL.path) else {
    fail("Model missing. Run tmp/model-venv/bin/python -I scripts/convert_rmvpe.py")
}

if !FileManager.default.fileExists(atPath: VocalModelPin.installedURL.path) {
    guard download else { fail("vocal model missing; run with --download") }
    let downloader = ModelDownloader(directory: VocalModelPin.directory)
    let reported = ProgressMark()
    note("downloading the vocal model (\(VocalModelPin.size / 1_000_000) MB)")
    let failure = await downloader.run { received in
        if reported.shouldReport(received) { note("received \(received / 1_000_000) MB") }
    }
    if let failure { fail("vocal model download failed: \(failure)", status: 1) }
    note("vocal model installed")
}

/// Prints progress every 10 MB.
final class ProgressMark: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Int64 = -1

    func shouldReport(_ received: Int64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let step = received / 10_000_000
        guard step != last else { return false }
        last = step
        return true
    }
}

// Reads the file into a capture in 4,096-frame chunks with contiguous host times, so the path is the app's.
let file: AVAudioFile
do {
    file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
} catch {
    fail("couldn't open the audio file: error \((error as NSError).code)", status: 1)
}
let format = file.processingFormat
let rate = format.sampleRate
let totalFrames = Int(file.length)
guard format.channelCount >= 1,
    let capture = TapCapture(sampleRate: rate, maxSeconds: Double(totalFrames) / rate + 1)
else { fail("the audio's sample rate or channels aren't usable", status: 1) }
capture.arm(fromHost: 0)
let chunkFrames = 4_096
guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)) else {
    fail("couldn't allocate a read buffer", status: 1)
}
var interleaved = [Float](repeating: 0, count: chunkFrames * 2)
var framesRead = 0
while framesRead < totalFrames {
    do {
        try file.read(into: buffer, frameCount: AVAudioFrameCount(chunkFrames))
    } catch {
        fail("couldn't read the audio file: error \((error as NSError).code)", status: 1)
    }
    let count = Int(buffer.frameLength)
    if count == 0 { break }
    guard let channels = buffer.floatChannelData else { fail("the audio isn't Float32", status: 1) }
    let right = Int(format.channelCount) > 1 ? 1 : 0
    for i in 0..<count {
        interleaved[2 * i] = channels[0][i]
        interleaved[2 * i + 1] = channels[right][i]
    }
    interleaved.withUnsafeBufferPointer {
        capture.appendStereo($0, frames: count, hostTime: Double(framesRead) / rate, restarted: false)
    }
    framesRead += count
}
let audioSeconds = Double(capture.frameCount) / rate
guard audioSeconds >= 1 else { fail("the audio is shorter than a second", status: 1) }

let loadStarted = DispatchTime.now().uptimeNanoseconds
let extractor: MelodyExtractor
do {
    let pitch = try RMVPEModel()
    let separator = try VocalModel(computeUnits: units)
    extractor = MelodyExtractor(separator: separator, pitch: pitch)
} catch {
    fail("couldn't load the models: error \((error as NSError).code)", status: 1)
}
let loadSeconds = Double(DispatchTime.now().uptimeNanoseconds - loadStarted) / 1e9

/// The process's memory footprint in MB, the number Activity Monitor shows as Memory.
func footprintMB() -> Int {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? Int(info.ri_phys_footprint / 1_000_000) : -1
}
var memoryNotes: [String] = []
if reportMemory { memoryNotes.append("after load \(footprintMB()) MB") }

let usable = SongSpan(0, audioSeconds)
let clock = SongClock(anchorTapHost: 0, anchorSong: 0)
let storedFrames = Int((audioSeconds * 100).rounded(.up))
var line = [MelodyFrame?](repeating: nil, count: storedFrames)
for excerpt in ExcerptPlan.excerpts(toLearn: [usable], usable: usable) {
    guard let cut = ExcerptPlan.captureFrames(for: excerpt, capture: capture, clock: clock, alignment: 0) else { continue }
    let stereo = capture.stereo(frames: cut.frames)
    let frames: [MelodyFrame?]
    do {
        frames = try extractor.frames(left: stereo.left, right: stereo.right, rate: rate, shouldContinue: { true })
    } catch {
        fail("couldn't read the melody: error \((error as NSError).code)", status: 1)
    }
    for span in excerpt.keep {
        let lower = max(Int((span.start * 100 - 1e-6).rounded(.up)), cut.firstStoredFrame)
        let upper = min(Int((span.end * 100 - 1e-6).rounded(.up)), storedFrames, cut.firstStoredFrame + frames.count)
        guard lower < upper else { continue }
        for k in lower..<upper { line[k] = frames[k - cut.firstStoredFrame] }
    }
}

if reportMemory { memoryNotes.append("after the work \(footprintMB()) MB") }
extractor.releaseSeparator()
if reportMemory {
    memoryNotes.append("after release \(footprintMB()) MB")
    // Core ML can give memory back some time after the model is gone.
    try? await Task.sleep(for: .seconds(3))
    memoryNotes.append("3 s later \(footprintMB()) MB")
}

var output = ""
var voiced = 0
for (k, frame) in line.enumerated() {
    var midi = ""
    var peak = ""
    if let frame {
        peak = String(format: "%.3f", frame.peak)
        if frame.peak > threshold {
            midi = String(format: "%.2f", frame.midi)
            voiced += 1
        }
    }
    output += String(format: "%.2f,%@,%@\n", Double(k) * 0.01, midi, peak)
}
print(output, terminator: "")

let timing = extractor.timing
let work = timing.separation + timing.melody
note(
    String(
        format: "audio %.1f s, load %.1f s, separation %.1f s (%.1f s per minute), melody %.1f s, frames %d, voiced %.1f%%",
        audioSeconds, loadSeconds, timing.separation, timing.separation / audioSeconds * 60, timing.melody,
        storedFrames, Double(voiced) / Double(max(storedFrames, 1)) * 100))
note(String(format: "processing %.1f s per minute of audio", work / audioSeconds * 60))
if reportMemory { note("memory footprint: " + memoryNotes.joined(separator: ", ")) }
