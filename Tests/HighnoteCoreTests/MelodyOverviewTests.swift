import Foundation
import Testing

@testable import HighnoteCore

@Suite struct MelodyOverviewTests {
    private static let duration = 600.0
    private static let columns = 800
    /// A scale that goes up and comes back, so no note is more than 2 semitones from the next.
    private static let notes: [Double] = [57, 59, 60, 62, 64, 62, 60, 59]
    private static let threshold = 0.2

    /// 600 s of held notes, 4 s each with vibrato, and a 2 s rest in every 20 s.
    private static func pitch(_ song: Double) -> Double? {
        guard song.truncatingRemainder(dividingBy: 20) < 18 else { return nil }
        return note(song) + 0.2 * sin(2 * Double.pi * 5.5 * song)
    }

    private static func note(_ song: Double) -> Double { notes[Int(song / 4) % notes.count] }

    /// Seven learned stretches whose edges fall inside columns, which are 0.75 s wide.
    private static let spans = [
        SongSpan(0, 40.3), SongSpan(60, 95.1), SongSpan(130, 131.2), SongSpan(200, 260.4), SongSpan(300, 301),
        SongSpan(400, 520.1), SongSpan(560.5, 599),
    ]

    /// A melody with every frame of the song filled in, and only `spans` marked as learned. The rests are frames below the voicing threshold.
    private static let melody: LearnedMelody = {
        var melody = LearnedMelody(duration: duration)
        for k in melody.frames.indices {
            let song = Double(k) * MelodyLine.frameSeconds
            // What is left in the frames outside the learned stretches is far from the song's pitch, so a column that
            // reads it can't pass for the melody.
            let stale = isLearned(song) ? 0.0 : 20
            melody.frames[k] = MelodyFrame(midi: (pitch(song) ?? note(song)) + stale, peak: pitch(song) == nil ? 0.1 : 0.9)
        }
        melody.learned = spans
        return melody
    }()

    private static let result = MelodyOverview.columns(melody, count: columns, threshold: threshold)
    private static let width = duration / Double(columns)

    private static func isLearned(_ song: Double) -> Bool { spans.contains { song >= $0.start && song < $0.end } }

    /// Whether frame `k` is one `frameRange(of:)` reads for a span.
    private static func isLearned(frame k: Int) -> Bool {
        spans.contains {
            Double(k) >= ($0.start / MelodyLine.frameSeconds - 1e-6).rounded(.up)
                && Double(k) < ($0.end / MelodyLine.frameSeconds - 1e-6).rounded(.up)
        }
    }

    /// What a column holds, worked out directly from every frame: the learned voiced frames within the reach,
    /// weighted by a Gaussian of their bin's distance from the column's middle, and how many are within the
    /// neighborhood.
    private static func reference(_ melody: LearnedMelody, middle: Double, learned: (Int) -> Bool)
        -> (mean: Double?, near: Int)
    {
        let sigma = MelodyOverview.sigmaSeconds
        var weighted = 0.0
        var weights = 0.0
        var near = 0
        let reach = Int((MelodyOverview.reachSeconds + MelodyOverview.binSeconds) / MelodyLine.frameSeconds)
        let center = Int(middle / MelodyLine.frameSeconds)
        for k in max(0, center - reach)...min(melody.frames.count - 1, center + reach) {
            guard learned(k), let frame = melody.frames[k], frame.peak > threshold else { continue }
            let bin = Int(Double(k) * MelodyLine.frameSeconds / MelodyOverview.binSeconds)
            let distance = abs((Double(bin) + 0.5) * MelodyOverview.binSeconds - middle)
            guard distance <= MelodyOverview.reachSeconds else { continue }
            if distance <= MelodyOverview.neighborhoodSeconds { near += 1 }
            let weight = exp(-distance * distance / (2 * sigma * sigma))
            weighted += weight * frame.midi
            weights += weight
        }
        return (weights > 0 ? weighted / weights : nil, near)
    }

    @Test func overviewNeverShowsWhatIsNotLearned() {
        #expect(Self.result.count == Self.columns)
        let needed = Int((MelodyOverview.minimumVoicedSeconds / MelodyLine.frameSeconds).rounded(.up))

        var filled = 0
        var outside = 0
        var reaching = 0
        for (column, value) in Self.result.enumerated() {
            let middle = (Double(column) + 0.5) * Self.width
            let expected = Self.reference(Self.melody, middle: middle, learned: Self.isLearned(frame:))
            guard Self.isLearned(middle) else {
                outside += 1
                if expected.near > 0 { reaching += 1 }
                #expect(value == nil, "column \(column) at \(middle) s is not learned, though \(expected.near) learned frames are near it")
                continue
            }
            guard expected.near >= needed, let mean = expected.mean else {
                #expect(value == nil, "column \(column) at \(middle) s has under half a second of learned voiced frames near it")
                continue
            }
            guard let value else {
                Issue.record("column \(column) at \(middle) s has learned voiced frames and no value")
                continue
            }
            filled += 1
            // The same weighted mean from the frames, which is nowhere near the +20 semitones that the frames outside
            // the learned stretches hold.
            #expect(abs(value - mean) < 1e-6, "column \(column) at \(middle) s is \(value), and the learned frames weigh to \(mean)")
        }
        // Many columns are outside every stretch, and some of them have learned frames near them.
        #expect(outside > 250 && filled > 250 && reaching > 5, "\(outside) outside, \(reaching) reaching, \(filled) filled")
    }

    /// `melody` with every frame learned, and `pitch` for the frames it has one in.
    private static func wholeSong(duration: Double, pitch: (Double) -> Double?) -> LearnedMelody {
        var melody = LearnedMelody(duration: duration)
        for k in melody.frames.indices {
            let song = Double(k) * MelodyLine.frameSeconds
            melody.frames[k] = MelodyFrame(midi: pitch(song) ?? 60, peak: pitch(song) == nil ? 0.1 : 0.9)
        }
        melody.learned = [SongSpan(0, duration)]
        return melody
    }

    /// The most two neighboring columns of a run differ by, and how many neighbors that looked at.
    private static func largestStep(_ columns: [Double?]) -> (step: Double, steps: Int) {
        var largest = 0.0
        var steps = 0
        for run in MelodyOverview.runs(columns) {
            for column in run.dropFirst() {
                guard let a = columns[column - 1], let b = columns[column] else { continue }
                steps += 1
                largest = max(largest, abs(a - b))
            }
        }
        return (largest, steps)
    }

    @Test func aLearnedStretchIsOneRunAndNeighboringColumnsMoveInSmallSteps() {
        // The rests are shorter than the neighborhood, so each of the seven stretches is one run, and the runs have a
        // column for each column whose middle is in the stretch.
        let runs = MelodyOverview.runs(Self.result)
        #expect(runs.count == Self.spans.count, "\(runs)")
        for (run, span) in zip(runs, Self.spans) {
            for column in run {
                let middle = (Double(column) + 0.5) * Self.width
                #expect(Self.isLearned(middle) && middle >= span.start && middle < span.end)
            }
        }

        // Neighbors share nearly all of their weight, so the largest step is the steepest slope of the smoothing of
        // the song's own change of register, times the column's width. The Gaussian's steepest slope is a change
        // divided by sigma times the square root of 2 pi, about 0.16 of it each second.
        // A song of held notes that change by 2 semitones every 4 s, with a 2 s rest every 20 s that leaves the mean to
        // the frames either side of it, at 800 columns of 0.75 s: at most 0.6.
        let scale = Self.wholeSong(duration: Self.duration) { Self.pitch($0) }
        let scaleSteps = Self.largestStep(MelodyOverview.columns(scale, count: Self.columns, threshold: Self.threshold))
        #expect(scaleSteps.steps > 700 && scaleSteps.step <= 0.6, "scale: largest step \(scaleSteps.step) in \(scaleSteps.steps)")

        // A melody that leaps an octave every 16 s, in a song of 215 s at 800 columns of 0.27 s: at most 0.6.
        let leaps = Self.wholeSong(duration: 215) { 60 + (Int($0 / 16) % 2 == 1 ? 12 : 0) }
        let leapSteps = Self.largestStep(MelodyOverview.columns(leaps, count: Self.columns, threshold: Self.threshold))
        #expect(leapSteps.steps > 700 && leapSteps.step <= 0.6, "leaps: largest step \(leapSteps.step) in \(leapSteps.steps)")
    }

    @Test func theRangeKeepsHoldingWhatIsOnScreenAndOnlyGrows() {
        // 200 columns spread over 57 to 63.
        let first: [Double?] = (0..<200).map { 57 + 6 * Double($0) / 199 }
        let range = MelodyOverview.range(of: first, keeping: nil)
        #expect(range.map { $0.low < 57 && $0.high > 63 && $0.span >= MelodyOverview.minimumSpan } == true)

        // More learned stretches inside it leave it as it is, and one stray column, which is under 5% of them, doesn't
        // stretch it.
        let inside: [Double?] = first + (0..<60).map { 58 + 4 * Double($0) / 59 }
        #expect(MelodyOverview.range(of: inside, keeping: range) == range)
        #expect(MelodyOverview.range(of: inside + [90], keeping: range) == range)

        // A higher stretch grows it, to hold its percentiles with 3 semitones to spare, and then it holds.
        let higher: [Double?] = inside + (0..<80).map { 70 + 6 * Double($0) / 79 }
        let grown = MelodyOverview.range(of: higher, keeping: range)
        #expect(grown?.low == range?.low)
        #expect(grown.map { $0.high > (range?.high ?? 0) + 5 && $0.high <= 76 + MelodyOverview.growMargin } == true)
        #expect(MelodyOverview.range(of: higher, keeping: grown) == grown)
        // It never shrinks, even when what is left is narrower.
        #expect(MelodyOverview.range(of: first.prefix(40).map { $0 }, keeping: grown) == grown)
        // With nothing to fit it is what it was.
        #expect(MelodyOverview.range(of: [nil, nil], keeping: grown) == grown)
        #expect(MelodyOverview.range(of: [], keeping: nil) == nil)
    }

    @Test func aMelodyWithNothingToShowHasNoColumnsOrNoPitches() {
        #expect(MelodyOverview.columns(Self.melody, count: 0, threshold: Self.threshold).isEmpty)
        #expect(MelodyOverview.columns(LearnedMelody(duration: 0), count: 10, threshold: Self.threshold).isEmpty)
        // One column is the middle of the song, 300 s, where the scale is in the middle of its range.
        let wide = Self.wholeSong(duration: Self.duration) { Self.pitch($0) }
        let one = MelodyOverview.columns(wide, count: 1, threshold: Self.threshold)
        #expect(one.count == 1 && one[0].map { abs($0 - 61) < 1.5 } == true, "\(one)")
        // Learned, and nothing voiced in it.
        var rests = Self.melody
        for k in rests.frames.indices { rests.frames[k] = MelodyFrame(midi: 60, peak: 0.1) }
        #expect(MelodyOverview.columns(rests, count: 100, threshold: Self.threshold).allSatisfy { $0 == nil })
        // What is left to learn is what Finish Learning would play.
        #expect(MelodyOverview.unlearned(duration: Self.duration, learned: Self.spans) == Self.melody.remaining())
    }

    @Test func theWorkingBandIsWhatThisListenHasHeardAndNotLearned() {
        let whole = RunPurpose.listen(SongSpan(0, 215))
        // A first listen with nothing learned: all of what has been heard.
        #expect(MelodyOverview.working(purpose: whole, heard: 30, learned: []) == [SongSpan(0, 30)])
        // One batch learned and the marker 20 seconds past it.
        #expect(MelodyOverview.working(purpose: whole, heard: 80, learned: [SongSpan(0, 60)]) == [SongSpan(60, 80)])
        // A learned stretch inside the heard range splits it in two.
        #expect(
            MelodyOverview.working(purpose: whole, heard: 130, learned: [SongSpan(0, 60), SongSpan(90, 110)])
                == [SongSpan(60, 90), SongSpan(110, 130)])
        // A listen that finishes a song starts mid-song: its band starts at its own start, not at the end of the learned
        // stretch before it, and learned stretches on both sides leave it alone.
        let finishing = RunPurpose.listen(SongSpan(80, 150))
        #expect(
            MelodyOverview.working(purpose: finishing, heard: 105, learned: [SongSpan(0, 80), SongSpan(150, 214)])
                == [SongSpan(80, 105)])
        #expect(MelodyOverview.working(purpose: finishing, heard: 105, learned: [SongSpan(0, 40)]) == [SongSpan(80, 105)])
        // Past the listen's end the band stops at it.
        #expect(MelodyOverview.working(purpose: finishing, heard: 160, learned: []) == [SongSpan(80, 150)])
    }

    @Test func noWorkingBandWithoutAListenThatHasHeardSomething() {
        let whole = RunPurpose.listen(SongSpan(0, 215))
        let take = RunPurpose.take(.fullRun(from: 0))
        #expect(MelodyOverview.working(purpose: whole, heard: nil, learned: []).isEmpty)
        #expect(MelodyOverview.working(purpose: whole, heard: 0, learned: []).isEmpty)
        #expect(MelodyOverview.working(purpose: .listen(SongSpan(80, 150)), heard: 80, learned: []).isEmpty)
        #expect(MelodyOverview.working(purpose: take, heard: 100, learned: []).isEmpty)
        #expect(MelodyOverview.working(purpose: nil, heard: 100, learned: []).isEmpty)
        // Everything heard is learned already.
        #expect(MelodyOverview.working(purpose: whole, heard: 50, learned: [SongSpan(0, 60)]).isEmpty)
    }

    @Test func aListenThatWrapsUpKeepsDrawingTheLastPositionItWasHeardAt() {
        let whole = RunPurpose.listen(SongSpan(0, 215))
        let remembered = ListenPosition(songID: "song", span: SongSpan(0, 215), heard: 214.2)
        func shown(
            live: Double? = nil, _ memory: ListenPosition? = remembered, song: String = "song", purpose: RunPurpose? = whole,
            phase: TakePhase = .finishing
        ) -> Double? {
            MelodyOverview.heardPosition(live: live, remembered: memory, songID: song, purpose: purpose, phase: phase).heard
        }
        // A live position is drawn as it is, and replaces what was remembered.
        let live = MelodyOverview.heardPosition(
            live: 90, remembered: remembered, songID: "song", purpose: whole, phase: .running)
        #expect(live.heard == 90)
        #expect(live.remembered == ListenPosition(songID: "song", span: SongSpan(0, 215), heard: 90))
        // Wrapping up the same listen of the same song draws the remembered one.
        #expect(shown() == 214.2)
        // Another song, another listen's span, no listen, a take, and a phase that isn't wrapping up draw none.
        #expect(shown(song: "other") == nil)
        #expect(shown(purpose: .listen(SongSpan(80, 150))) == nil)
        #expect(shown(purpose: nil) == nil)
        #expect(shown(purpose: .take(.fullRun(from: 0))) == nil)
        #expect(shown(phase: .running) == nil)
        #expect(shown(phase: .idle) == nil)
        #expect(shown(phase: .preparing) == nil)
        #expect(shown(live: nil, nil) == nil)
    }

    @Test func aRememberedPositionNeverOutlivesItsRunOrCarriesToAnotherListen() {
        let whole = RunPurpose.listen(SongSpan(0, 215))
        let rest = RunPurpose.listen(SongSpan(80, 150))
        var memory: ListenPosition?
        func frame(live: Double?, song: String = "song", _ purpose: RunPurpose?, _ phase: TakePhase) -> Double? {
            let result = MelodyOverview.heardPosition(
                live: live, remembered: memory, songID: song, purpose: purpose, phase: phase)
            memory = result.remembered
            return result.heard
        }
        #expect(frame(live: nil, whole, .running) == nil)
        #expect(frame(live: 120, whole, .running) == 120)
        // The run stops hearing the song while the same listen wraps up, with a frame or two between its phases.
        #expect(frame(live: nil, whole, .running) == nil)
        #expect(frame(live: nil, whole, .finishing) == 120)
        #expect(frame(live: nil, whole, .finishing) == 120)
        // The run is over: nothing is left to carry to the next listen of the same song, even one that wraps up at once.
        #expect(frame(live: nil, nil, .idle) == nil)
        #expect(frame(live: nil, whole, .finishing) == nil)
        // A queued listen of the song's other stretch doesn't start from the first listen's position.
        #expect(frame(live: 140, whole, .running) == 140)
        #expect(frame(live: nil, rest, .running) == nil)
        #expect(frame(live: nil, rest, .finishing) == nil)
        // Nor does another song.
        #expect(frame(live: 100, rest, .running) == 100)
        #expect(frame(live: nil, song: "other", rest, .finishing) == nil)
    }

    @Test func theFirstBatchIsExplainedOnlyDuringAWholeSongListenWithNothingLearned() {
        let whole = RunPurpose.listen(SongSpan(0, 215))
        let rest = RunPurpose.listen(SongSpan(100, 214))
        let take = RunPurpose.take(.fullRun(from: 0))
        #expect(MelodyOverview.explainsFirstBatch(purpose: whole, duration: 215, learned: nil))
        #expect(MelodyOverview.explainsFirstBatch(purpose: whole, duration: 215, learned: []))
        #expect(MelodyOverview.explainsFirstBatch(purpose: whole, duration: nil, learned: nil))
        #expect(!MelodyOverview.explainsFirstBatch(purpose: whole, duration: 215, learned: [SongSpan(0, 60)]))
        #expect(!MelodyOverview.explainsFirstBatch(purpose: rest, duration: 215, learned: nil))
        #expect(!MelodyOverview.explainsFirstBatch(purpose: take, duration: 215, learned: nil))
        #expect(!MelodyOverview.explainsFirstBatch(purpose: nil, duration: 215, learned: nil))
    }

    @Test func theDashesDriftForwardAndRepeatEachPeriod() {
        // A dash pattern's phase is how far into it the line starts, so a pattern that moves forward has a shrinking
        // phase, and one period later it is where it began.
        func phase(_ seconds: Double) -> Double { MelodyOverview.dashPhase(seconds: seconds, speed: 8, period: 8) }
        #expect(phase(0) == 0)
        #expect(phase(0.25) == 6)
        #expect(phase(0.5) == 4)
        #expect(phase(0.75) == 2)
        #expect(phase(1) == 0)
        #expect(phase(3.25) == 6)
        #expect(MelodyOverview.dashPhase(seconds: .nan, speed: 8, period: 8) == 0)
    }
}
