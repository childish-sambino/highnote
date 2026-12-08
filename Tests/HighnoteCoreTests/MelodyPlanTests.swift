import Testing

@testable import HighnoteCore

@Suite struct MelodyPlanTests {
    /// 15 gaps of 3 to 70 s between 14 learned stretches, in a 600 s song.
    private static let gapLengths = [3.0, 70, 12, 40, 8, 25, 5, 60, 33, 4, 18, 55, 9, 21, 30]
    private static let learnedLengths = [Double](repeating: 15, count: 13) + [12]

    private static func layout() -> (learned: [SongSpan], gaps: [SongSpan]) {
        var learned: [SongSpan] = []
        var gaps: [SongSpan] = []
        var at = 0.0
        for (i, gap) in gapLengths.enumerated() {
            gaps.append(SongSpan(at, at + gap))
            at += gap
            if i < learnedLengths.count {
                learned.append(SongSpan(at, at + learnedLengths[i]))
                at += learnedLengths[i]
            }
        }
        return (learned, gaps)
    }

    @Test func excerptPlanTilesWhatIsLeftToLearn() {
        let (learned, gaps) = Self.layout()
        let usable = SongSpan(0, 600)
        let gapSeconds: Double = gaps.reduce(0) { $0 + $1.length }
        let learnedSeconds: Double = learned.reduce(0) { $0 + $1.length }
        #expect(abs(gapSeconds + learnedSeconds - 600) < 1e-9)
        #expect(SongSpans.gaps(in: usable, learned: learned, minimum: 0) == gaps)

        let excerpts = ExcerptPlan.excerpts(toLearn: gaps, usable: usable)
        let keeps = excerpts.flatMap(\.keep)

        let covered = SongSpans.union(keeps)
        #expect(covered == SongSpans.intersect(gaps, [usable]))
        let sorted = keeps.sorted { $0.start < $1.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(a.end <= b.start) }

        let regions = SongSpans.union(
            gaps.map { SongSpan(max(0, $0.start - 5), min(600, $0.end + 5)) })
        for excerpt in excerpts {
            #expect(excerpt.audio.length <= 60 + 1e-9)
            for keep in excerpt.keep {
                let atRegionStart = regions.contains { abs($0.start - excerpt.audio.start) < 1e-9 }
                let atRegionEnd = regions.contains { abs($0.end - excerpt.audio.end) < 1e-9 }
                #expect(keep.start >= excerpt.audio.start && keep.end <= excerpt.audio.end)
                #expect(atRegionStart || keep.start - excerpt.audio.start >= 2.5 - 1e-9)
                #expect(atRegionEnd || excerpt.audio.end - keep.end >= 2.5 - 1e-9)
            }
        }
    }

    @Test func aGrowingFirstListenKeepsItsFinishedExcerpts() {
        let early = ExcerptPlan.excerpts(toLearn: [SongSpan(0, 200)], usable: SongSpan(0, 200))
        let ready = ExcerptPlan.ready(early)
        let whole = ExcerptPlan.excerpts(toLearn: [SongSpan(0, 600)], usable: SongSpan(0, 600))

        #expect(ready.count == early.count - 1)
        #expect(Array(whole.prefix(ready.count)) == ready)
        // The piece that ends at 200 is cut short there, and the whole song's piece at that place is longer.
        let truncated = early.last
        #expect(truncated?.lastInRegion == true)
        #expect(truncated?.audio.end == 200)
        #expect(!ready.contains { $0.audio.end == 200 })
    }

    @Test(arguments: [
        // landed, first sound, capture end, silence from, trusted until, reached end, expected
        (30.0, 31.2 as Double?, 80.0, nil as Double?, 100.0, false, SongSpan(31.7, 79.5) as SongSpan?),
        (0.4, 0.9, 80, nil, 100, false, SongSpan(0, 79.5)),
        (30, 31.2, 80, 70, 100, false, SongSpan(31.7, 69.5)),
        (30, 31.2, 80, nil, 60, false, SongSpan(31.7, 59.5)),
        (30, 31.2, 100, nil, 100, true, SongSpan(31.7, 215)),
        (30, nil, 80, nil, 100, false, nil),
        (30, 79.8, 80, nil, 100, false, nil),
    ])
    func heardSpanTrimsFadesAndUserStops(
        landed: Double, firstSound: Double?, end: Double, silenceFrom: Double?, trustedUntil: Double,
        reachedSongEnd: Bool, expected: SongSpan?
    ) {
        let span = HeardSpan.usable(
            landed: landed, firstSound: firstSound, end: end, silenceFrom: silenceFrom, trustedUntil: trustedUntil,
            reachedSongEnd: reachedSongEnd, duration: 215)
        #expect(span?.start == expected?.start || abs((span?.start ?? .nan) - (expected?.start ?? .nan)) < 1e-9)
        #expect(span?.end == expected?.end || abs((span?.end ?? .nan) - (expected?.end ?? .nan)) < 1e-9)
        #expect((span == nil) == (expected == nil))
    }

    @Test func excerptsOfSpansThatAreNotForwardAndFiniteArePlannedAsNothing() {
        let good = SongSpan(0, 100)
        #expect(!ExcerptPlan.excerpts(toLearn: [good], usable: good).isEmpty)
        for usable in [
            SongSpan(.nan, 100), SongSpan(0, .nan), SongSpan(0, .infinity), SongSpan(-.infinity, 100),
            SongSpan(100, 0), SongSpan(5, 5), SongSpan(0, 1e12),
        ] {
            #expect(ExcerptPlan.excerpts(toLearn: [good], usable: usable).isEmpty)
        }
        for learn in [SongSpan(.nan, 10), SongSpan(0, .infinity), SongSpan(-.infinity, 50)] {
            #expect(ExcerptPlan.excerpts(toLearn: [good, learn], usable: good).isEmpty)
        }
        // A stretch to learn that would tile into billions of excerpts.
        #expect(ExcerptPlan.excerpts(toLearn: [SongSpan(0, 1e12)], usable: SongSpan(0, 1e12)).isEmpty)
        // A span to learn that runs backward has nothing in it.
        #expect(ExcerptPlan.excerpts(toLearn: [SongSpan(50, 20)], usable: good).isEmpty)
    }

    /// A capture that starts 3.2173 s into the run, 23.7 ms behind the stored song, asked for an excerpt that
    /// starts before the capture does.
    @Test func aCutStaysOnTheGridWhenTheCaptureStartsLate() throws {
        let rate = 48_000.0
        let capture = try #require(TapCapture(sampleRate: rate, maxSeconds: 60))
        capture.arm(fromHost: 1234.57)
        let silence = [Float](repeating: 0.01, count: 2 * 4800)
        for chunk in 0..<100 {
            silence.withUnsafeBufferPointer {
                capture.appendStereo($0, frames: 4800, hostTime: 1234.57 + Double(chunk) * 0.1, restarted: false)
            }
        }
        let clock = SongClock(anchorTapHost: 1234.57, anchorSong: 3.2173)
        let alignment = 0.0237
        let excerpt = Excerpt(audio: SongSpan(0, 30), keep: [SongSpan(0, 30)], lastInRegion: true)

        let cut = try #require(ExcerptPlan.captureFrames(for: excerpt, capture: capture, clock: clock, alignment: alignment))

        // The first grid frame the capture has is 3.25 s, not the excerpt's 0.
        #expect(cut.firstStoredFrame == 325)
        #expect(abs(cut.startSong + alignment - Double(cut.firstStoredFrame) * 0.01) < 1.0 / rate)
        #expect(cut.frames.lowerBound > 0 && cut.frames.upperBound <= capture.frameCount)

        // Frames an extractor would return for the cut land where the stored song has them.
        let line = (0..<cut.frames.count / 480).map { testMelody(cut.startSong + Double($0) * 0.01) }
        for (i, midi) in line.enumerated() {
            let storedTime = Double(cut.firstStoredFrame + i) * 0.01
            #expect(abs(midi - testMelody(storedTime - alignment)) < 0.01)
        }
    }

    @Test func aCutOfSomethingThatIsNotANumberIsRefused() throws {
        let capture = try #require(TapCapture(sampleRate: 48_000))
        capture.arm(fromHost: 0)
        let audio = [Float](repeating: 0.01, count: 2 * 96_000)
        audio.withUnsafeBufferPointer { capture.appendStereo($0, frames: 96_000, hostTime: 0, restarted: false) }
        let excerpt = Excerpt(audio: SongSpan(0, 2), keep: [SongSpan(0, 2)], lastInRegion: true)
        let clock = SongClock(anchorTapHost: 0, anchorSong: 0)
        #expect(ExcerptPlan.captureFrames(for: excerpt, capture: capture, clock: clock, alignment: 0) != nil)
        for alignment in [Double.nan, .infinity, 1e300] {
            #expect(ExcerptPlan.captureFrames(for: excerpt, capture: capture, clock: clock, alignment: alignment) == nil)
        }
        let broken = SongClock(anchorTapHost: .nan, anchorSong: 0)
        #expect(ExcerptPlan.captureFrames(for: excerpt, capture: capture, clock: broken, alignment: 0) == nil)
        let faraway = Excerpt(audio: SongSpan(1e300, .infinity), keep: [], lastInRegion: true)
        #expect(ExcerptPlan.captureFrames(for: faraway, capture: capture, clock: clock, alignment: 0) == nil)
        #expect(
            HeardSpan.usable(
                landed: 10, firstSound: .nan, end: 80, silenceFrom: nil, trustedUntil: 80, reachedSongEnd: false, duration: 215)
                == nil)
        #expect(
            HeardSpan.usable(
                landed: 10, firstSound: 11, end: .infinity, silenceFrom: .nan, trustedUntil: 80, reachedSongEnd: false,
                duration: 215) == nil)
    }
}
