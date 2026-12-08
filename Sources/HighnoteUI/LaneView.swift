import HighnoteCore
import SwiftUI

/// The pitch lane of a take: the song's melody as a band, the singer's line over it, and a dot at the playhead.
///
/// Each frame reads the pitch history for a window of 10 s and works on that window alone. The song is never walked:
/// the pitch range of a take on a learned song is worked out once for the take and again when the lane's height
/// changes, and the learned notes in view come from `LearnedLane.target`, which bisects to them.
struct LaneView: View {
    let feed: any LaneFeed
    @State private var memo = LaneMemo()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation) { _ in
                let scene = memo.scene(feed: feed, height: geometry.size.height, reduceMotion: reduceMotion)
                Canvas { context, size in
                    LanePainter.draw(&context, size: size, scene: scene)
                }
                .accessibilityElement()
                .accessibilityLabel(ReportCopy.laneLabel)
                .accessibilityValue(LaneSpeech.value(scene.head))
            }
        }
    }
}

/// What the lane remembers from one frame to the next. It is a plain class that the view mutates while drawing and
/// never observes. The octave note and the live line's range start over when the take's clock changes. The range of a
/// take on a learned song is fitted once for the take and kept through its clock being anchored and through its end.
@MainActor
public final class LaneMemo {
    /// How much of the pitch history a frame reads, in seconds.
    static let windowSeconds = 10.0
    /// How far back the live line's range follows the song's notes, in seconds.
    static let recentSeconds = 3.0

    public init() {}

    private var key: SongClock?
    /// The voiced notes a take on a learned song can play, with what they were read for. They serve the frames of one
    /// take, so the take's clock being anchored or the take ending doesn't read them again, and the next take does.
    private var learned: (key: LearnedNotesKey, midis: [Double])?
    private var fixed: (height: Double, range: PitchRange?)?
    private var follow: PitchRange?
    private var move: (from: PitchRange, start: Double)?
    private var note = OctaveNote()
    /// How many times the learned notes have been read, which is once per take.
    public private(set) var learnedReads = 0

    /// What one frame draws, worked out from `feed`. This is all of a frame's work except drawing it.
    public func scene(feed: any LaneFeed, height: Double, reduceMotion: Bool) -> LanePainter.Scene {
        let now = feed.now()
        let clock = feed.clock
        let upcoming = feed.upcoming
        if clock != key {
            key = clock
            follow = nil
            move = nil
            note.reset()
        }

        let window = LearnedLane.window(now: now, drawsUpcoming: upcoming != nil)
        let since = now - Self.windowSeconds
        let snapshot = feed.snapshot(since: since)
        let inputLatency = feed.inputLatency
        let outputLatency = feed.outputLatency
        let singer = snapshot.singer.map { PitchPoint(time: $0.time - inputLatency, midi: $0.midi) }
        var target = snapshot.target.map { PitchPoint(time: $0.time + outputLatency, midi: $0.midi) }
        if let upcoming, let clock {
            target = LearnedLane.target(
                melody: upcoming.melody, clock: clock, alignment: feed.alignment, outputLatency: outputLatency, live: target,
                from: since, to: window.to, runSong: upcoming.songRange, threshold: upcoming.threshold)
        }

        let frame = LaneFrame.make(
            LaneInput(now: now, from: window.from, to: window.to, singer: singer, target: target))
        let range = self.range(upcoming: upcoming, clock: clock, target: target, now: now, height: height, reduceMotion: reduceMotion)
        let octave = note.update(now: now, dominantShift: frame.dominantShift)
        return LanePainter.Scene(
            trace: frame.trace, range: range, from: window.from, to: window.to, playhead: now, head: frame.head,
            note: octave.flatMap { ReportCopy.octaveNote(shift: $0) })
    }

    /// A take on a learned song keeps one range for its whole length, and one with nothing learned follows the song's
    /// line.
    private func range(
        upcoming: UpcomingLine?, clock: SongClock?, target: [PitchPoint], now: Double, height: Double, reduceMotion: Bool
    ) -> PitchRange {
        if let upcoming {
            let frame = LearnedNotesKey(
                clock: clock, melody: upcoming.melody, threshold: upcoming.threshold, songRange: upcoming.songRange)
            if let cached = learned, let kept = LearnedNotesKey.keeping(cached.key, for: frame) {
                learned = (kept, cached.midis)
            } else {
                let span = upcoming.songRange
                learned = (
                    frame,
                    upcoming.melody.points(from: span.lowerBound, to: span.upperBound, threshold: upcoming.threshold)
                        .compactMap(\.midi)
                )
                learnedReads += 1
                fixed = nil
            }
            if fixed?.height != height, let midis = learned?.midis {
                fixed = (height, LaneRange.fitting(midis, height: height))
            }
            if let range = fixed?.range { return range }
        }

        var recent: [Double] = []
        for point in target where point.time >= now - Self.recentSeconds && point.time <= now {
            if let midi = point.midi { recent.append(midi) }
        }
        let wanted = LaneRange.following(follow, recentMedian: LaneRange.median(recent), height: height)
        if let current = follow, wanted.center != current.center {
            move = reduceMotion ? nil : (shown(current, now: now), now)
        }
        follow = wanted
        return shown(wanted, now: now)
    }

    /// `range` partway through the move to it that began at `move.start`.
    private func shown(_ range: PitchRange, now: Double) -> PitchRange {
        guard let move else { return range }
        let progress = (now - move.start) / LaneRange.followSeconds
        guard progress < 1 else {
            self.move = nil
            return range
        }
        return LaneRange.eased(from: move.from, to: range, progress: progress)
    }
}
