import Foundation
import HighnoteCore

/// Made-up songs, melodies, and singing for the screens. Nothing here is real: the song is the invented "Lantern
/// Weather" from the tests' fixtures, and every number is generated from a seed, so the data behind a render is the
/// same every time.
enum Fixtures {
    static let lantern = TrackInfo(
        title: "Lantern Weather", artist: "The Placeholder Band", album: "Test Fixtures", duration: 215,
        persistentID: "FIXTURE-LANTERN")
    static let harbor = TrackInfo(
        title: "Quiet Harbor", artist: "The Placeholder Band", album: "Test Fixtures", duration: 180,
        persistentID: "FIXTURE-HARBOR")

    /// The made-up song's synced lyrics, as `Tests/HighnoteCoreTests/Fixtures/made_up_song.lrc` holds them.
    static let lyrics = """
[ti:Lantern Weather]
[ar:The Placeholder Band]
[al:Test Fixtures]
[length:03:35]
[by:made up for the Highnote tests]
[00:10.00]Paper boats are sailing down the gutter
[00:13.00]Every window on the street is lit in amber
[00:16.00]I counted all the pigeons on the wire
[00:19.00]Seven of them argued over breakfast
[00:22.00]The baker hums a tune he never finishes
[00:25.00]And the station clock runs a minute fast
[00:28.00]
[00:30.00]Hold the lantern higher
[00:32.50]Let the weather find us
[00:35.00]Rain on the tin roof keeps the time
[00:37.50]Nobody minds the puddles here
[00:40.00]Hold the lantern higher
[00:42.50]Let the weather find us
[00:45.00]Thunder rolls like marbles on the floor
[00:47.50]And the kettle whistles back
[00:50.00]Hold the lantern higher
[00:52.50]Let the weather find us
[00:55.00]Every cloud is wearing yellow boots
[00:57.50]Tonight the sky is ours to borrow
[01:00.00]
[01:16.00]The tram goes by with nobody aboard
[01:19.00]Its bell is ringing for the moths
[01:22.00]A letter waits beneath the welcome mat
[01:25.00]Addressed to someone on the moon
[01:34.00]The postman shrugs and tips his cap
[01:37.00]And whistles all the way downhill
[01:40.00]
[01:42.00]Hold the lantern higher
[01:44.50]Let the weather find us
[01:47.00]Rain on the tin roof keeps the time
[01:49.50]Nobody minds the puddles here
[01:52.00]Hold the lantern higher
[01:54.50]Let the weather find us
[01:57.00]Thunder rolls like marbles on the floor
[01:59.50]And the kettle whistles back
[02:02.00]Hold the lantern higher
[02:04.50]Let the weather find us
[02:07.00]Every cloud is wearing yellow boots
[02:09.50]Tonight the sky is ours to borrow
[02:12.00]
[02:20.00]Oh, the lanterns
[02:23.00]
[02:30.00]If the river forgets its name
[02:37.00]We will paint it on the bridge
[02:44.00]If the morning comes too soon
[02:51.00]We will keep it in a jar
[02:59.00]Hold the lantern higher
[03:01.50]Let the weather find us
[03:04.00]Rain on the tin roof keeps the time
[03:06.50]Nobody minds the puddles here
[03:09.00]Hold the lantern higher
[03:11.50]Let the weather find us
[03:14.00]Thunder rolls like marbles on the floor
[03:16.50]And the kettle whistles back
[03:19.00]Hold the lantern higher
[03:21.50]Let the weather find us
[03:24.00]Every cloud is wearing yellow boots
[03:26.50]Tonight the sky is ours to borrow
[03:29.00]
"""

    static let entries = SyncedLyrics.parse(lyrics).entries
    static let lineWindows = SongSections.lineWindows(entries, duration: lantern.duration)
    /// The 10 parts of the song, cut from its lyrics.
    static let sections = SongSections.sections(from: lineWindows)
    static let clock = SongClock(anchorTapHost: 1000, anchorSong: 0)
    static let inputLatency = 0.004
    static let outputLatency = 0.16
    /// A singer reading's host time lags the song by the output latency and the input latency, as the mic stamps it.
    static let singerLag = inputLatency + outputLatency
    static let threshold = 0.2

    // MARK: The melody

    private struct Note {
        var start: Double
        var end: Double
        var midi: Double
    }

    private static let scale: [Double] = [57, 59, 60, 62, 64, 65, 67, 69, 71]
    private static let contour = [0, 2, 4, 3, 1, 5]
    private static let leapLine = "Hold the lantern higher"
    private static let leapSeconds = 1.2

    /// Four to six notes of a C-major pattern in each lyric line, with rests between lines. A line repeated in a
    /// chorus gets the same notes each time, and each "Hold the lantern higher" line leaps up an octave on its last
    /// note, held for 1.2 s.
    private static let notes: [Note] = {
        let texts = entries.filter { !$0.text.isEmpty }.map(\.text)
        var result: [Note] = []
        for (window, text) in zip(lineWindows, texts) {
            let base = text.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 } % scale.count
            let leaps = text == leapLine
            let count = 4 + base % 3
            let from = window.start + 0.1
            let to = window.end - 0.15
            let bodyEnd = leaps ? to - leapSeconds : to
            let bodyCount = leaps ? count - 1 : count
            let length = (bodyEnd - from) / Double(bodyCount)
            for k in 0..<bodyCount {
                let midi = scale[(base + contour[k % contour.count]) % scale.count]
                result.append(Note(start: from + Double(k) * length + 0.02, end: from + Double(k + 1) * length - 0.02, midi: midi))
            }
            if leaps {
                let midi = scale[(base + contour[(bodyCount) % contour.count]) % scale.count]
                result.append(Note(start: bodyEnd, end: to, midi: midi + 12))
            }
        }
        return result.sorted { $0.start < $1.start }
    }()

    /// The song's melody at `song` seconds, or nil in a rest. Notes longer than 0.6 s carry a small vibrato.
    static func melody(_ song: Double) -> Double? {
        var low = 0
        var high = notes.count
        while low < high {
            let mid = (low + high) / 2
            if notes[mid].start <= song { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let note = notes[low - 1]
        guard song < note.end else { return nil }
        guard note.end - note.start > 0.6 else { return note.midi }
        return note.midi + 0.15 * sin(2 * Double.pi * 5.5 * (song - note.start))
    }

    /// A learned melody whose frames are `melody` inside `learned`, the fixture melody unless another is given.
    static func learnedMelody(
        learned: [SongSpan], duration: Double = 215, melody line: (Double) -> Double? = Fixtures.melody
    ) -> LearnedMelody {
        var result = LearnedMelody(duration: duration)
        result.learned = learned
        for span in learned {
            let first = Int((span.start / MelodyLine.frameSeconds).rounded(.up))
            let last = min(Int((span.end / MelodyLine.frameSeconds).rounded(.down)), result.frames.count)
            for k in first..<max(first, last) {
                if let midi = line(Double(k) * MelodyLine.frameSeconds) {
                    result.frames[k] = MelodyFrame(midi: midi, peak: 0.9)
                }
            }
        }
        return result
    }

    /// `melody` over `from...to` as readings every 10 ms, nil in a rest. It is the fixture melody unless another is given.
    static func targetPoints(from: Double, to: Double, melody line: (Double) -> Double? = Fixtures.melody) -> [SongPoint] {
        let first = Int((from / MelodyLine.frameSeconds).rounded(.up))
        let last = Int((to / MelodyLine.frameSeconds).rounded(.down))
        return (first..<max(first, last)).map { k in
            let song = Double(k) * MelodyLine.frameSeconds
            return SongPoint(song: song, midi: line(song))
        }
    }

    // MARK: The rough part

    /// One piece of the rough part's melody, in seconds from the part's start. A note holds `to`, with a vibrato when it
    /// lasts 0.6 s or more, and a move slides linearly from `from` to `to`.
    private struct RoughEvent {
        var isNote: Bool
        var start: Double
        var end: Double
        var from: Double
        var to: Double

        static func note(_ start: Double, _ end: Double, _ midi: Double) -> RoughEvent {
            RoughEvent(isNote: true, start: start, end: end, from: midi, to: midi)
        }

        static func move(_ start: Double, _ end: Double, _ from: Double, _ to: Double) -> RoughEvent {
            RoughEvent(isNote: false, start: start, end: end, from: from, to: to)
        }
    }

    /// 18 s of melody that scoops into its phrases, slides between its notes, and leaves a stray fragment of 5 frames in
    /// a rest (at 5.25 s). Every slide steps no more than a third of a semitone per frame, so each phrase is one stretch
    /// of the song's line. The gaps between events are rests.
    private static let roughEvents: [RoughEvent] = [
        .move(0.0, 0.1, 64.5, 67), .note(0.1, 1.0, 67), .move(1.0, 1.12, 67, 63), .note(1.12, 2.6, 63),
        .move(2.6, 2.66, 63, 65), .note(2.66, 2.86, 65), .move(2.86, 2.92, 65, 63), .note(2.92, 4.9, 63),
        .note(5.25, 5.30, 56.5),
        .move(5.6, 5.7, 55.5, 58), .note(5.7, 7.0, 58), .move(7.0, 7.08, 58, 60), .note(7.08, 7.3, 60),
        .move(7.3, 7.38, 60, 58), .note(7.38, 9.2, 58), .move(9.2, 9.5, 58, 53), .note(9.5, 10.4, 53),
        .move(11.0, 11.1, 64.5, 67), .note(11.1, 11.8, 67), .move(11.8, 11.92, 67, 63), .note(11.92, 13.2, 63),
        .move(13.2, 13.26, 63, 62), .note(13.26, 14.0, 62),
        .note(14.3, 16.6, 63), .move(16.6, 16.7, 63, 65), .note(16.7, 17.0, 65), .move(17.0, 17.1, 65, 63),
        .note(17.1, 17.9, 63),
    ]

    /// The part of the song the rough melody and its singer are placed at the start of.
    static let roughPart = 0

    /// The song's melody at `song` seconds with the rough part's events placed at the start of part `roughPart`, and the
    /// fixture melody everywhere else.
    static func roughMelody(_ song: Double) -> Double? {
        let at = song - sections[roughPart].start
        guard at >= 0, at < 18 else { return melody(song) }
        guard let event = roughEvents.first(where: { $0.start <= at && at < $0.end }) else { return nil }
        if !event.isNote { return event.from + (event.to - event.from) * (at - event.start) / (event.end - event.start) }
        return event.to + (event.end - event.start >= 0.6 ? 0.2 * sin(2 * Double.pi * 5.5 * song) : 0)
    }

    // MARK: Singing

    /// A seeded xorshift generator, so a fixture's singing never changes.
    struct Generator {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        }

        mutating func unit() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }

        mutating func range(_ low: Double, _ high: Double) -> Double {
            low + (high - low) * unit()
        }
    }

    static let readingsPerSecond = 187.5

    /// A singer's readings over `from...to`, 187.5 a second, following the melody. About `inTune` of the stretches sit
    /// within 50 cents of the note and the rest sit 70 to 250 cents off, or around `lean` cents when it is given, on the
    /// side `lean` points to. About `coverage` of the stretches where the song has a note are voiced, a tenth to three
    /// tenths of a second at a time, and readings in a rest are unvoiced. `octave` shifts every reading (or those inside
    /// `octaveSpan`) by that many semitones, and `glitches` single readings land far off, as a pitch detector's slips do.
    static func singerLine(
        from: Double, to: Double, inTune: Double, lean: Double = 0, coverage: Double = 0.95, octave: Double = 0,
        octaveSpan: ClosedRange<Double>? = nil, glitches: Int = 0, seed: UInt64
    ) -> [SongPoint] {
        var random = Generator(seed: seed)
        let step = 1 / readingsPerSecond
        let count = max(0, Int(((to - from) / step).rounded(.down)))
        var points: [SongPoint] = []
        points.reserveCapacity(count)
        var segmentEnd = -Double.infinity
        var offset = 0.0
        // The pitch detector loses the voice for a stretch at a time, a consonant or a breath, not a reading here and
        // there.
        var voicedEnd = -Double.infinity
        var voiced = true
        // The pitch being sung before any octave shift, which slides toward each goal with a 25 ms time constant.
        var sung: Double?
        let glide = 1 - exp(-step / 0.025)
        for k in 0..<count {
            let song = from + Double(k) * step
            if song >= segmentEnd {
                segmentEnd = song + 0.2
                if random.unit() < inTune {
                    offset = random.range(-30, 30)
                } else {
                    // With a median to match, the flat stretches sit around it, and otherwise they are anywhere from a
                    // little over half a step to two and a half.
                    let size = lean == 0 ? random.range(70, 250) : max(70, abs(lean) * random.range(0.7, 1.3))
                    offset = (lean < 0 ? -1 : 1) * size
                }
            }
            if song >= voicedEnd {
                voicedEnd = song + random.range(0.1, 0.3)
                voiced = random.unit() < coverage
            }
            guard let target = melody(song), voiced else {
                points.append(SongPoint(song: song, midi: nil))
                sung = nil
                continue
            }
            // A singer slides to each new note and each new offset instead of jumping to it.
            let goal = target + (offset + 6 * sin(song * 9)) / 100
            let here = sung.map { $0 + (goal - $0) * glide } ?? goal
            sung = here
            var midi = here
            if let octaveSpan { if octaveSpan.contains(song) { midi += octave } } else { midi += octave }
            points.append(SongPoint(song: song, midi: midi))
        }
        let slips: [Double] = [-19, -24, 12]
        for g in 0..<glitches where points.count >= 2 {
            let at = Int(random.unit() * Double(points.count - 2))
            for j in 0..<(1 + g % 2) where points[at + j].midi != nil {
                points[at + j].midi = points[at + j].midi.map { $0 + slips[g % slips.count] }
            }
        }
        return points
    }

    /// The singer of the rough part, from half a second before the part to half a second after its 18 s, at 187.5
    /// readings a second. Each reading glides toward the melody less a third of a semitone and a wobble of 0.3, and is
    /// unvoiced in the melody's rests and where the stray fragment sits. Five stretches, in seconds from the part's
    /// start, are wrong on purpose: a dip to 7 semitones under the song for a tenth of a second (2.0 to 2.1), a real
    /// wrong note 3 semitones high (12.4 to 12.6), a stretch sung 10 under (14.8 to 16.05), an octave slip (7.8 to 8.1),
    /// and a slip of the pitch detector 19.02 under (3.40 to 3.55) that is preceded by 8 ms of unvoiced readings. The
    /// stretch after the rest scoops up from 7 semitones under the song over its first tenth of a second (5.6 to 5.7).
    static func roughSinger() -> [SongPoint] {
        let start = sections[roughPart].start
        let step = 1 / readingsPerSecond
        let glide = 1 - exp(-step / 0.025)
        var sung: Double?
        var points: [SongPoint] = []
        for k in 0..<Int(19 / step) {
            let song = start - 0.5 + Double(k) * step
            let at = song - start
            guard let target = roughMelody(song), !(5.2..<5.35).contains(at) else {
                points.append(SongPoint(song: song, midi: nil))
                sung = nil
                continue
            }
            let scoopUnder: Double = (5.6..<5.7).contains(at) ? 6.7 * (1 - (at - 5.6) / 0.1) : 0
            let goal = target - 0.33 + 0.3 * sin(2 * Double.pi * 6 * song) + ((12.4..<12.6).contains(at) ? 3 : 0)
                - ((2.0..<2.1).contains(at) ? 7 : 0) - scoopUnder
            let here = sung.map { $0 + (goal - $0) * glide } ?? goal
            sung = here
            var midi: Double? = here
            if (14.8..<16.05).contains(at) { midi? -= 10 }
            if (7.8..<8.1).contains(at) { midi? -= 12 }
            if (3.40..<3.55).contains(at) { midi? -= 19.02 }
            if (3.392..<3.40).contains(at) { midi = nil }
            points.append(SongPoint(song: song, midi: midi))
        }
        return points
    }

    // MARK: Grades

    static func level(_ inTune: Double) -> GradeLevel {
        inTune >= 0.70 ? .spotOn : inTune >= 0.50 ? .close : inTune >= 0.30 ? .gettingThere : .workOnIt
    }

    static func grade(_ inTune: Double, close: Double? = nil, median: Double = 0, coverage: Double = 0.85) -> SectionOutcome {
        .graded(
            SectionGrade(
                inTune: inTune, close: close ?? min(1, inTune + 0.2), medianCents: median, coverage: coverage,
                pairs: 1_200, level: level(inTune)))
    }

    // MARK: Takes

    static func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
    }

    /// A fixed moment, so the tries table reads the same on any day.
    static func date(minute: Int) -> Date {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 12
        parts.day = 1
        parts.hour = 15
        parts.minute = minute
        return Calendar.current.date(from: parts)!
    }

    /// A saved take of the parts in `results`, with synthetic readings for each so the plot agrees with the number.
    static func take(
        _ n: Int, kind: TakeKind, minute: Int, songStart: Double, songEnd: Double, sections: [SongSection],
        results: [SectionResult]
    ) -> (summary: TakeSummary, tracks: TakeTracks) {
        var singer: [SongPoint] = []
        for result in results {
            let section = sections[result.section]
            switch result.outcome {
            case .graded(let grade):
                singer += singerLine(
                    from: section.start - 1, to: section.end + 1, inTune: grade.inTune, lean: grade.medianCents,
                    coverage: grade.coverage, glitches: 3, seed: UInt64(n * 100 + result.section))
            case .couldntHear(let coverage):
                singer += singerLine(
                    from: section.start - 1, to: section.end + 1, inTune: 0.3, coverage: coverage,
                    seed: UInt64(n * 100 + result.section))
            case .noMelody, .notSung: break
            }
        }
        let summary = TakeSummary(
            id: id(n), date: date(minute: minute), kind: kind, songStart: songStart, songEnd: songEnd,
            results: results, alignment: 0.02)
        let tracks = TakeTracks(singer: singer, target: targetPoints(from: songStart, to: songEnd))
        return (summary, tracks)
    }
}
