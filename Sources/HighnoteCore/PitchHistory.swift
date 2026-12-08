import Foundation
import Synchronization

/// One pitch reading. `time` is raw host seconds, and a nil `midi` means unvoiced.
public struct PitchPoint: Sendable, Equatable {
    public var time: Double
    public var midi: Double?

    public init(time: Double, midi: Double?) {
        self.time = time
        self.midi = midi
    }
}

public struct PitchSnapshot: Sendable {
    public var singer: [PitchPoint]
    public var target: [PitchPoint]

    public init(singer: [PitchPoint], target: [PitchPoint]) {
        self.singer = singer
        self.target = target
    }
}

/// The singer's and the song's recent pitch points, written by the pitch threads and read by the display.
public final class PitchHistory: Sendable {
    private struct State {
        var singer: [PitchPoint] = []
        var target: [PitchPoint] = []
    }

    private static let keep = 4096
    private static let trimAbove = 8192

    private let state = Mutex(State())

    public init() {}

    public func appendSinger(_ points: [PitchPoint]) {
        guard !points.isEmpty else { return }
        state.withLock { Self.append(points, to: &$0.singer) }
    }

    public func appendTarget(_ points: [PitchPoint]) {
        guard !points.isEmpty else { return }
        state.withLock { Self.append(points, to: &$0.target) }
    }

    public func clearTarget() {
        state.withLock { $0.target.removeAll() }
    }

    public func clear() {
        state.withLock {
            $0.singer.removeAll()
            $0.target.removeAll()
        }
    }

    /// Each track from its first point at or after `since`.
    public func snapshot(since: Double) -> PitchSnapshot {
        state.withLock { PitchSnapshot(singer: Self.suffix($0.singer, since: since), target: Self.suffix($0.target, since: since)) }
    }

    private static func append(_ points: [PitchPoint], to track: inout [PitchPoint]) {
        track.append(contentsOf: points)
        if track.count > trimAbove { track.removeFirst(track.count - keep) }
    }

    private static func suffix(_ track: [PitchPoint], since: Double) -> [PitchPoint] {
        var start = track.count
        while start > 0 && track[start - 1].time >= since { start -= 1 }
        return Array(track[start...])
    }
}
