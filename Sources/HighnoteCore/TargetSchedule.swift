import Foundation

/// Decides which frames of each model window to publish: every frame once, the first time it sits at least
/// `lagFrames` behind the newest audio, so a frame's right-hand context is nearly complete when it is read.
public struct TargetSchedule: Sendable {
    public static let frames = 128
    public static let lagFrames = 15

    public private(set) var lastPublished: Int64?

    public init() {}

    public mutating func reset() {
        lastPublished = nil
    }

    /// Frame `f` of the window ending at `end` is centered at segment sample `end - 20,320 + f * 160`.
    public mutating func framesToPublish(windowEnd end: Int64) -> [(frame: Int, center: Int64)] {
        let hop = Int64(TargetAudioFeed.hop)
        let windowStart = end - Int64(TargetAudioFeed.windowSamples)
        var result: [(frame: Int, center: Int64)] = []
        for f in 0...(Self.frames - 1 - Self.lagFrames) {
            let center = windowStart + Int64(f) * hop
            if center < 0 { continue }
            if let lastPublished, center <= lastPublished { continue }
            result.append((f, center))
        }
        if let last = result.last { lastPublished = last.center }
        return result
    }
}
