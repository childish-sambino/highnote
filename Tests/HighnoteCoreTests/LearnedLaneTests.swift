import Foundation
import Testing

@testable import HighnoteCore

@Suite struct LearnedLaneTests {
    private static let latency = 0.16

    /// A song of `duration` seconds with `testMelody` learned over `spans`.
    private static func melody(duration: Double, learned spans: [SongSpan]) -> LearnedMelody {
        var melody = LearnedMelody(duration: duration)
        let frames = (0..<LearnedMelody.frameCount(duration: duration)).map { k in
            MelodyFrame(midi: testMelody(Double(k) * 0.01), peak: 0.9) as MelodyFrame?
        }
        melody.merge(frames, firstFrame: 0, keep: spans)
        return melody
    }

    /// The take's own line on the mix over `hosts`, one reading every 10 ms, shifted by the output latency as the lane
    /// shifts it.
    private static func live(_ hosts: ClosedRange<Double>) -> [PitchPoint] {
        stride(from: hosts.lowerBound, through: hosts.upperBound, by: 0.01).map {
            PitchPoint(time: $0 + latency, midi: 55)
        }
    }

    private static func isLearned(_ song: Double, _ spans: [SongSpan]) -> Bool {
        spans.contains { $0.start <= song && song < $0.end }
    }

    @Test func theStoredLineTakesOverInsideLearnedStretchesWithoutAGap() {
        let spans = [SongSpan(10, 20), SongSpan(30, 40)]
        let melody = Self.melody(duration: 215, learned: spans)
        let clock = SongClock(anchorTapHost: 1000, anchorSong: 0)
        let alignment = 0.03
        let track = LearnedLane.target(
            melody: melody, clock: clock, alignment: alignment, outputLatency: Self.latency, live: Self.live(1005...1045),
            from: 1005, to: 1045, threshold: 0.2)

        // Live readings fall away wherever the stored song has learned notes: the take's song time plus the alignment.
        let liveSong = track.filter { $0.midi == 55 }.map { clock.song(tapHost: $0.time - Self.latency) + alignment }
        #expect(liveSong.count > 1_000 && !liveSong.contains { Self.isLearned($0, spans) })
        // The stored notes sit at their song time minus the alignment, in the heard frame.
        let stored = track.filter { $0.midi != 55 }
        #expect(stored.count == 2_000)
        for point in stored {
            let song = clock.song(tapHost: point.time - Self.latency) + alignment
            let k = (song / 0.01).rounded()
            #expect(abs(song - k * 0.01) < 1e-9 && Self.isLearned(song, spans))
            #expect(abs(point.time - (clock.tapHost(song: k * 0.01 - alignment) + Self.latency)) < 1e-9)
        }
        // Where a learned stretch meets a live one, in either direction, the track has no hole.
        let times = track.map(\.time)
        #expect(times == times.sorted())
        let steps = zip(times, times.dropFirst()).map { $1 - $0 }
        #expect(steps.max()! <= 0.02 + 1e-9, "the widest step is \(steps.max()!)")
    }

    @Test func upcomingNotesReachThePlayheadsWindowAndNoFurther() {
        let melody = Self.melody(duration: 215, learned: [SongSpan(0, 214)])
        let clock = SongClock(anchorTapHost: 1000, anchorSong: 30)
        let now = 1020.0
        let window = LearnedLane.window(now: now, drawsUpcoming: true)
        #expect(abs(window.from - (now - 2.4)) < 1e-9 && abs(window.to - (now + 3.6)) < 1e-9)
        let track = LearnedLane.target(
            melody: melody, clock: clock, alignment: -0.02, outputLatency: Self.latency, live: [], from: window.from,
            to: window.to, threshold: 0.2)
        // 3.6 s ahead of the playhead is on the lane, and nothing beyond its right edge.
        let last = track.last!.time
        #expect(last <= window.to && window.to - last <= 0.011)
        #expect(track.first!.time >= window.from && track.first!.time - window.from <= 0.011)
        #expect(track.count >= 599 && track.count <= 601)
        // The lane that doesn't draw upcoming notes keeps its playhead where it was.
        let plain = LearnedLane.window(now: now, drawsUpcoming: false)
        #expect(abs(plain.from - (now - 5.1)) < 1e-9 && abs(plain.to - (now + 0.9)) < 1e-9)
    }

    @Test func aRetryAndAMidSongStartShowNothingFromBeforeTheTakeOrAfterItsEnd() {
        let melody = Self.melody(duration: 215, learned: [SongSpan(0, 214)])
        // A retry of 60 to 75 s, with a 3 s run-up and a short tail: the take lands at 57 s and stops at 75.9 s.
        let clock = SongClock(anchorTapHost: 1000, anchorSong: 57.02)
        let run = 57.02...75.9
        let alignment = 0.045
        func track(at now: Double) -> [PitchPoint] {
            let window = LearnedLane.window(now: now, drawsUpcoming: true)
            return LearnedLane.target(
                melody: melody, clock: clock, alignment: alignment, outputLatency: Self.latency, live: [],
                from: window.from, to: window.to, runSong: run, threshold: 0.2)
        }
        let songs = { (points: [PitchPoint]) in points.map { clock.song(tapHost: $0.time - Self.latency) } }

        // At the take's start the lane's left side and the part of its right side before the take are empty of notes.
        let start = track(at: 1000.0 + 0.16)
        #expect(!start.isEmpty && songs(start).min()! >= 57.02 - 1e-9)
        #expect(songs(start).max()! <= 57.02 + 3.6 + 0.011)
        // Near the end the notes stop where the take does, though the song goes on.
        let end = track(at: 1000 + (75.9 - 57.02) - 1 + Self.latency)
        #expect(songs(end).max()! <= 75.9 + 1e-9 && songs(end).max()! >= 75.9 - 0.011)
        // After it, there is nothing to draw.
        #expect(track(at: 1000 + (75.9 - 57.02) + 8).isEmpty)
    }

    @Test func theLastSecondsOfASongDrawWhateverIsLearnedAndNothingMore() {
        // The learner leaves the last second alone, so the stored line ends at 214 s.
        let melody = Self.melody(duration: 215, learned: [SongSpan(180, 214)])
        let clock = SongClock(anchorTapHost: 1000, anchorSong: 150)
        let alignment = -0.03
        let window = LearnedLane.window(now: 1000 + 62 + Self.latency, drawsUpcoming: true)
        let live = Self.live((1000 + 62 - 8)...(1000 + 62 + 4))
        let track = LearnedLane.target(
            melody: melody, clock: clock, alignment: alignment, outputLatency: Self.latency, live: live, from: window.from,
            to: window.to, runSong: 150...214.7, threshold: 0.2)
        let stored = track.filter { $0.midi != 55 }
        #expect(!stored.isEmpty)
        #expect(stored.map { clock.song(tapHost: $0.time - Self.latency) + alignment }.max()! < 214)
        // Past the stored line's end the take's own line draws on, with no step.
        let times = track.map(\.time)
        #expect(zip(times, times.dropFirst()).map { $1 - $0 }.max()! <= 0.02 + 1e-9)
    }

    @Test func aFullSongsStretchesAreReadOnlyWhereTheWindowIs() {
        // Ten minutes with 40 learned stretches: the track holds exactly what the window holds, whichever window it is.
        var generator = SeededGenerator(seed: 5)
        var spans: [SongSpan] = []
        var cursor = 2.0
        for _ in 0..<40 {
            let length = 3.0 + Double(generator.next() % 1_000) / 100
            spans.append(SongSpan(cursor, cursor + length))
            cursor += length + 1.0 + Double(generator.next() % 800) / 100
        }
        let melody = Self.melody(duration: 600, learned: spans)
        #expect(melody.learned.count == 40)
        let clock = SongClock(anchorTapHost: 5000, anchorSong: 0)
        var withNotes = 0
        for _ in 0..<200 {
            let alignment = (Double(generator.next() % 1_000) / 1_000 - 0.5) * 0.4
            let song = Double(generator.next() % 59_000) / 100
            let window = LearnedLane.window(now: 5000 + song + Self.latency, drawsUpcoming: true)
            let track = LearnedLane.target(
                melody: melody, clock: clock, alignment: alignment, outputLatency: Self.latency, live: [], from: window.from,
                to: window.to, threshold: 0.2)

            // Every learned frame whose place on the lane is inside the window, found by looking at the frames near it.
            var expected: [PitchPoint] = []
            let near = Int(((song + alignment) * 100).rounded())
            for k in max(near - 400, 0)..<min(near + 800, melody.frames.count) {
                let stored = Double(k) * 0.01
                guard melody.learned.contains(where: { $0.start <= stored && stored < $0.end }) else { continue }
                let time = clock.tapHost(song: stored - alignment) + Self.latency
                if time > window.from + 1e-4 && time < window.to - 1e-4 {
                    expected.append(PitchPoint(time: time, midi: melody.frames[k].flatMap { $0.peak > 0.2 ? $0.midi : nil }))
                }
            }
            let inner = track.filter { $0.time > window.from + 1e-4 && $0.time < window.to - 1e-4 }
            #expect(inner == expected)
            #expect(track.allSatisfy { $0.time >= window.from - 1e-4 && $0.time <= window.to + 1e-4 })
            if !track.isEmpty { withNotes += 1 }
        }
        #expect(withNotes > 100)
    }

    @Test func aWindowTooWideForAnIntegerStillReadsTheLearnedNotes() {
        let melody = Self.melody(duration: 215, learned: [SongSpan(10, 20), SongSpan(30, 40)])
        let clock = SongClock(anchorTapHost: 1000, anchorSong: 0)
        let track = LearnedLane.target(
            melody: melody, clock: clock, alignment: 0.01, outputLatency: Self.latency, live: [],
            from: -Double.greatestFiniteMagnitude, to: Double.greatestFiniteMagnitude, threshold: 0.2)
        #expect(track.count == 2_000)
    }

    @Test func easingMovesTheDrawnNotesByTheStepAndFlipsOnlyReadingsAtTheEdges() {
        let spans = [SongSpan(10, 20), SongSpan(30, 40)]
        let melody = Self.melody(duration: 215, learned: spans)
        let clock = SongClock(anchorTapHost: 1000, anchorSong: 0)
        let live = Self.live(1005...1045)
        func track(_ alignment: Double) -> [PitchPoint] {
            LearnedLane.target(
                melody: melody, clock: clock, alignment: alignment, outputLatency: Self.latency, live: live, from: 1005,
                to: 1045, threshold: 0.2)
        }
        var alignment = 0.0
        var before = track(alignment)
        // Every step of an alignment easing from 0 toward 0.05 and back toward -0.02.
        for target in [0.05, -0.02] {
            while abs(alignment - target) > 1e-12 {
                alignment = LiveAlignment.eased(alignment, toward: target)
                let after = track(alignment)
                let moved = LiveAlignment.stepSeconds
                // A stored note keeps its midi and moves by at most the step.
                let beforeStored = before.filter { $0.midi != 55 }
                let afterStored = after.filter { $0.midi != 55 }
                let common = min(beforeStored.count, afterStored.count)
                #expect(abs(beforeStored.count - afterStored.count) <= Int(moved / 0.01) + 1)
                for (a, b) in zip(beforeStored.prefix(common), afterStored.prefix(common)) {
                    #expect(abs(a.time - b.time) <= moved + 0.011)
                }
                // Live readings change hands only within a step of where a stored stretch begins or ends.
                let beforeLive = Set(before.filter { $0.midi == 55 }.map(\.time))
                let afterLive = Set(after.filter { $0.midi == 55 }.map(\.time))
                for time in beforeLive.symmetricDifference(afterLive) {
                    let song = clock.song(tapHost: time - Self.latency)
                    let edges = spans.flatMap { [$0.start, $0.end] }
                    #expect(edges.contains { abs(song + alignment - $0) <= moved + 0.011 })
                }
                before = after
            }
        }
        #expect(abs(alignment + 0.02) < 1e-12)
    }

    @Test func theAlignmentEasesInStepsWithoutOvershooting() {
        var alignment = 0.0
        var steps: [Double] = []
        while abs(alignment - 0.05) > 1e-12 {
            let next = LiveAlignment.eased(alignment, toward: 0.05)
            steps.append(next - alignment)
            alignment = next
        }
        #expect(steps.count == 10 && steps.allSatisfy { abs($0 - 0.005) < 1e-12 })
        // A target that changes on the way is followed the same way, and a missing one leaves it where it is.
        #expect(abs(LiveAlignment.eased(0.03, toward: -0.2) - 0.025) < 1e-12)
        #expect(LiveAlignment.eased(0.03, toward: nil) == 0.03)
        #expect(LiveAlignment.eased(0.03, toward: .nan) == 0.03)
        #expect(abs(LiveAlignment.eased(0.048, toward: 0.05) - 0.05) < 1e-12)
        // Two estimates agree within 4 ms, and one with nothing before it is not yet trusted.
        #expect(LiveAlignment.accepted(0.0504, previous: 0.0463) == nil)
        #expect(LiveAlignment.accepted(0.0504, previous: 0.0466) == 0.0504)
        #expect(LiveAlignment.accepted(0.05, previous: nil) == nil)
    }
}
