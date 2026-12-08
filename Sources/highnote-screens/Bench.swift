import Foundation
import HighnoteCore
import HighnoteUI

/// A lane feed over a 600 s song's worth of readings, sliced the way the pitch history slices them: a window of the
/// newest readings, up to the moment being drawn.
@MainActor
private final class BenchLane: LaneFeed {
    var nowValue = 0.0
    let singer: [PitchPoint]
    let singerTimes: [Double]
    var inputLatency = Fixtures.inputLatency
    var outputLatency = Fixtures.outputLatency
    var upcoming: UpcomingLine?
    var clock: SongClock? = SongClock(anchorTapHost: 0, anchorSong: 0)
    var alignment = 0.0

    init(singer: [PitchPoint], upcoming: UpcomingLine) {
        self.singer = singer
        singerTimes = singer.map(\.time)
        self.upcoming = upcoming
    }

    func now() -> Double { nowValue }

    func snapshot(since: Double) -> PitchSnapshot {
        PitchSnapshot(
            singer: Array(singer[Self.first(after: since, in: singerTimes)..<Self.first(after: nowValue, in: singerTimes)]),
            target: [])
    }

    private static func first(after time: Double, in times: [Double]) -> Int {
        var low = 0
        var high = times.count
        while low < high {
            let mid = (low + high) / 2
            if times[mid] < time { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// Times the lane's work for one frame on a 600 s learned song, 1/60 s apart.
///
/// What is timed is `LaneMemo.scene`, the function the lane calls every frame: the pitch history slice, the two
/// latency maps, `LearnedLane.target`, `LaneFrame.make`, and the memo's bookkeeping. `LanePainter`'s path building is
/// timed on its own, with no graphics context. Rasterizing the paths, which the system does, is not timed.
@MainActor
enum Bench {
    static let seconds = 600.0
    static let frames = 600
    static let budgetMicroseconds = 1_000.0
    static let laneSize = CGSize(width: 850, height: 685)

    /// The made-up song's melody, repeated to fill `seconds`.
    private static func melody(_ song: Double) -> Double? {
        Fixtures.melody(song.truncatingRemainder(dividingBy: Fixtures.lantern.duration))
    }

    /// The made-up song's melody learned for all of `seconds`.
    private static func learnedMelody() -> LearnedMelody {
        var result = LearnedMelody(duration: seconds)
        result.learned = [SongSpan(0, seconds - 1)]
        for k in 0..<Int((seconds - 1) / MelodyLine.frameSeconds) {
            if let midi = melody(Double(k) * MelodyLine.frameSeconds) {
                result.frames[k] = MelodyFrame(midi: midi, peak: 0.9)
            }
        }
        return result
    }

    private static func microseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1e6 + Double(parts.attoseconds) / 1e12
    }

    private static func report(_ name: String, _ samples: [Double]) -> Double {
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        let p99 = sorted[min(sorted.count - 1, sorted.count * 99 / 100)]
        print("\(name): median \(Int(median.rounded())) µs, p99 \(Int(p99.rounded())) µs over \(samples.count) frames")
        return median
    }

    /// Walks one memo through the takes of a session and checks how often it reads the learned notes, and what range the
    /// lane then shows: once for a take even though its clock is anchored after its first frame, not again when the
    /// take ends and trims its range, and again for each later take, including a practice of the first part, which
    /// starts where a full run from 0 started and is shown the part's range, not the full run's.
    static func readsLearnedNotesOncePerTake() -> Bool {
        let melody = learnedMelody()
        let threshold = Fixtures.threshold
        let lane = BenchLane(singer: [], upcoming: UpcomingLine(melody: melody, songRange: 0...(seconds - 1), threshold: threshold))
        let memo = LaneMemo()
        var range = PitchRange(low: 0, high: 0)
        func frames(_ count: Int = 5) {
            for _ in 0..<count {
                lane.nowValue += 1 / 60
                range = memo.scene(feed: lane, height: laneSize.height, reduceMotion: true).range
            }
        }
        /// A take: some frames before its clock is anchored, then some after.
        func take(clock: SongClock, range songRange: ClosedRange<Double>, melody: LearnedMelody = melody) {
            lane.clock = nil
            lane.upcoming = UpcomingLine(melody: melody, songRange: songRange, threshold: threshold)
            frames()
            lane.clock = clock
            frames()
        }
        var reads: [(String, Int)] = []

        lane.nowValue = 20
        take(clock: SongClock(anchorTapHost: 0, anchorSong: 0), range: 0...(seconds - 1))
        reads.append(("a full run, its clock anchored after the first frames", memo.learnedReads))
        let full = range

        lane.upcoming = UpcomingLine(melody: melody, songRange: 0...45.5, threshold: threshold)
        frames()
        reads.append(("the run ending and trimming its song range", memo.learnedReads))
        let trimmed = range

        take(clock: SongClock(anchorTapHost: 500, anchorSong: 0), range: 0...(seconds - 1))
        reads.append(("a second full run on the same melody", memo.learnedReads))

        take(clock: SongClock(anchorTapHost: 900, anchorSong: 0), range: 0...15.6)
        reads.append(("a practice of the first part, which starts where the full run did", memo.learnedReads))
        let practice = range

        let fresh = LaneMemo()
        lane.nowValue += 1 / 60
        let alone = fresh.scene(feed: lane, height: laneSize.height, reduceMotion: true).range

        var grown = melody
        grown.learned = [SongSpan(0, seconds - 1), SongSpan(seconds - 1, seconds)]
        take(clock: SongClock(anchorTapHost: 1300, anchorSong: 0), range: 0...15.6, melody: grown)
        reads.append(("a take on a melody that grew", memo.learnedReads))

        func text(_ range: PitchRange) -> String { String(format: "%.2f to %.2f", range.low, range.high) }
        print("learned notes read, by step: \(reads.map { "\($0.0) \($0.1)" }.joined(separator: "; "))")
        print("ranges: full run \(text(full)), after it ended \(text(trimmed)), practice of part 0 \(text(practice)), the same practice on a fresh memo \(text(alone))")
        let expected = [1, 1, 2, 3, 4]
        let readsOK = reads.map(\.1) == expected
        let rangesOK = trimmed == full && practice == alone && practice != full && practice.span < full.span
        print(readsOK && rangesOK ? "bench: learned notes read once per take, and a practice is shown its part's range" : "bench: learned notes read \(reads.map(\.1)), expected \(expected), or the ranges are wrong")
        return readsOK && rangesOK
    }

    /// Draws the learned-melody overview on a 600 s song 600 times at one size and checks that its layout is built once,
    /// not again for each draw, and again only when a learned stretch is added, the size changes, or the song does.
    static func buildsTheOverviewOnlyWhenWhatItShowsChanges() -> Bool {
        var melody = learnedMelody()
        melody.learned = [SongSpan(0, 200), SongSpan(300, seconds - 1)]
        let memo = OverviewMemo()
        let size = CGSize(width: 800, height: 160)
        let clock = ContinuousClock()
        func layout(_ melody: LearnedMelody?, _ size: CGSize, song: String = "A") {
            _ = memo.layout(melody: melody, duration: seconds, songID: song, size: size, thickness: 6)
        }
        let first = microseconds(clock.measure { layout(melody, size) })
        for _ in 0..<frames { layout(melody, size) }
        let drawn = memo.builds
        melody.learned = [SongSpan(0, 220), SongSpan(300, seconds - 1)]
        for _ in 0..<frames { layout(melody, size) }
        let grown = memo.builds
        layout(melody, CGSize(width: 900, height: 160))
        let resized = memo.builds
        layout(melody, CGSize(width: 900, height: 160), song: "B")
        let changed = memo.builds
        // A first listen has no melody for its first minute: the layout is built from the song's length, once.
        let blank = OverviewMemo()
        for _ in 0..<frames { _ = blank.layout(melody: nil, duration: seconds, songID: "A", size: size, thickness: 6) }
        print("overview: first layout of 600 s at 800 points \(Int(first.rounded())) µs; builds after \(frames) draws \(drawn), after a learned stretch grew \(grown), after a resize \(resized), after another song \(changed); with no melody \(blank.builds)")
        let ok = drawn == 1 && grown == 2 && resized == 3 && changed == 4 && blank.builds == 1
        print(ok ? "bench: overview built once per change" : "bench: overview built \(drawn), \(grown), \(resized), \(changed), \(blank.builds) times, expected 1, 2, 3, 4, 1")
        return ok
    }

    /// Times the report plot of the rough part, 18 s of notes, slides, and slips. It is built when a try is shown and its
    /// columns again for each size, never per frame, so the figure is printed and not held to the lane's budget.
    private static func reportPlotTimings(clock: ContinuousClock) {
        let part = Fixtures.sections[Fixtures.roughPart]
        let learned = Fixtures.learnedMelody(learned: [SongSpan(0, 214)], melody: Fixtures.roughMelody)
            .points(from: part.start - 1, to: part.end + 1, threshold: Fixtures.threshold)
        let singer = Fixtures.roughSinger()
        var plot: ReportPlot?
        let make = microseconds(
            clock.measure {
                plot = ReportPlot.make(section: part, singer: singer, target: [], learned: learned, alignment: 0)
            })
        guard let plot else { return }
        let builds = (0..<50).map { _ in microseconds(clock.measure { _ = plot.columns(count: 575) }) }.sorted()
        print(
            "report plot of an 18 s part: make \(Int(make.rounded())) µs, columns at 575: median "
                + "\(Int(builds[builds.count / 2].rounded())) µs over \(builds.count) builds")
    }

    /// Prints the timings. Returns whether the scene build's median is inside the budget.
    static func run() -> Bool {
        guard readsLearnedNotesOncePerTake(), buildsTheOverviewOnlyWhenWhatItShowsChanges() else { return false }
        // The made-up singer, looped to run the whole 600 s at the mic's rate, stamped as the mic stamps it.
        var singer: [PitchPoint] = []
        for loop in 0..<Int((seconds / Fixtures.lantern.duration).rounded(.up)) {
            let offset = Double(loop) * Fixtures.lantern.duration
            for point in Fixtures.singerLine(from: 0, to: Fixtures.lantern.duration, inTune: 0.8, glitches: 40, seed: UInt64(loop + 1))
            where point.song + offset < seconds {
                singer.append(PitchPoint(time: point.song + offset + Fixtures.singerLag, midi: point.midi))
            }
        }
        let upcoming = UpcomingLine(melody: learnedMelody(), songRange: 0...(seconds - 1), threshold: Fixtures.threshold)
        let lane = BenchLane(singer: singer, upcoming: upcoming)
        let memo = LaneMemo()
        let clock = ContinuousClock()
        let start = 20.0

        // The first frame of a take also works out its pitch range from every learned note, once.
        lane.nowValue = start
        let first = microseconds(clock.measure { _ = memo.scene(feed: lane, height: laneSize.height, reduceMotion: true) })
        print("first frame of a take, which builds its range: \(Int(first.rounded())) µs")

        var scenes: [Double] = []
        var paths: [Double] = []
        for index in 0..<frames {
            lane.nowValue = start + Double(index) / 60
            var scene: LanePainter.Scene?
            scenes.append(
                microseconds(clock.measure { scene = memo.scene(feed: lane, height: laneSize.height, reduceMotion: true) }))
            guard let scene else { continue }
            paths.append(microseconds(clock.measure { _ = LanePainter.buildPaths(for: scene, size: laneSize) }))
        }
        let median = report("LaneMemo.scene", scenes)
        _ = report("LanePainter path building", paths)
        let inside = median < budgetMicroseconds
        reportPlotTimings(clock: clock)
        #if DEBUG
            print(
                "bench: an unoptimized debug build runs this work about 20 times slower than the app's, so the \(Int(budgetMicroseconds)) µs budget applies to `swift run -c release highnote-screens --bench`."
            )
            return true
        #else
            print(inside ? "bench: inside the \(Int(budgetMicroseconds)) µs budget" : "bench: OVER the \(Int(budgetMicroseconds)) µs budget")
            return inside
        #endif
    }
}
