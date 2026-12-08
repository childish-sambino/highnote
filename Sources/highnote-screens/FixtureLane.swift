import HighnoteCore
import HighnoteUI

/// A lane with a fixed moment and fixed readings. `snapshot(since:)` slices the arrays the way the pitch history does.
@MainActor
final class FixtureLane: LaneFeed {
    var nowValue = 1000.0
    var singer: [PitchPoint] = []
    var target: [PitchPoint] = []
    var inputLatency = Fixtures.inputLatency
    var outputLatency = Fixtures.outputLatency
    var upcoming: UpcomingLine?
    var clock: SongClock?
    var alignment = 0.0

    func now() -> Double { nowValue }

    func snapshot(since: Double) -> PitchSnapshot {
        PitchSnapshot(singer: singer.filter { $0.time >= since }, target: target.filter { $0.time >= since })
    }
}
