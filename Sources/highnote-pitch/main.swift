import AVFoundation
import Foundation
import HighnoteCore

// Runs the singer's pitch tracker over an audio file the way the app runs it over the mic, and prints one
// `seconds,midi` line per reading (an empty midi means unvoiced). For tuning the detector against a reference.
//
// usage: highnote-pitch <audio file> [window size] [key maximum ratio] [minimum clarity] [continuing clarity] [hold hops] [band limited: 1 or 0]

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: highnote-pitch <audio file> [window] [key ratio] [clarity]\n".utf8))
    exit(2)
}

let file = try AVAudioFile(forReading: URL(fileURLWithPath: arguments[1]))
let format = file.processingFormat
guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { exit(1) }
try file.read(into: buffer)
guard let channels = buffer.floatChannelData else { exit(1) }
let frames = Int(buffer.frameLength)
let channelCount = Int(format.channelCount)
var mono = [Float](repeating: 0, count: frames)
for c in 0..<channelCount {
    for i in 0..<frames { mono[i] += channels[c][i] / Float(channelCount) }
}

var tracker = SingerTracker(sampleRate: format.sampleRate, windowSize: arguments.count > 2 ? Int(arguments[2]) : nil)
if arguments.count > 3, let ratio = Double(arguments[3]) { tracker.keyMaximumRatio = ratio }
if arguments.count > 4, let clarity = Double(arguments[4]) { tracker.minimumClarity = clarity }
if arguments.count > 5, let clarity = Double(arguments[5]) { tracker.continuingClarity = clarity }
if arguments.count > 6, let hops = Int(arguments[6]) { tracker.holdHops = hops }
if arguments.count > 7 { tracker.bandLimited = arguments[7] == "1" }

// The mic delivers 512 frames per IO cycle.
var output = ""
var start = 0
while start < frames {
    let end = min(start + 512, frames)
    for point in tracker.process(Array(mono[start..<end]), startTime: Double(start) / format.sampleRate) {
        output += String(format: "%.4f,", point.time) + (point.midi.map { String(format: "%.3f", $0) } ?? "") + "\n"
    }
    start = end
}
print(output, terminator: "")
