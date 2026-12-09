import Foundation

/// What a stretch of the lane draws: the song's band, the part of it the singer was inside, and the singer's line
/// folded into the band's octave.
public struct BandTrace: Sendable {
    /// The song's voiced stretches, each to be drawn as a band one semitone tall.
    public var band: [[PitchPoint]]
    /// The song's stretches that an inside singer reading matched, at or before `hitsThrough`.
    public var hits: [HitRun]
    /// The singer's stretches, shifted into the octave of the song's note they matched.
    public var singer: [[PitchPoint]]
    /// How each singer reading lined up with the song, nil where it was unvoiced or had no song reading beside it.
    public var matches: [BandMatch?]
    /// The octave shift each voiced singer reading is drawn with, nil for the unvoiced ones (see `shifts`).
    public var shifts: [Double?]
    /// The song's voiced readings, which `matches` index into.
    public var line: VoicedLine

    /// Each voiced singer reading's match against the song, by the grader's own matcher: the nearest voiced song
    /// reading within `TakeScorer.matchWindow`, and inside when the octave-folded offset is within the in-tune limit.
    public static func matches(_ singer: [PitchPoint], target: VoicedLine) -> [BandMatch?] {
        var result = [BandMatch?](repeating: nil, count: singer.count)
        for index in 0..<singer.count {
            guard let midi = singer[index].midi, let note = target.nearest(to: singer[index].time) else { continue }
            let (shift, inside) = OctaveFold.shiftAndInside(midi, toward: target.midis[note])
            result[index] = BandMatch(target: note, shift: shift, inside: inside)
        }
        return result
    }

    /// How long matched readings must keep asking for the same other octave before the drawn line moves to it. A dip
    /// between two notes lasts about a tenth of a second, and a singer who really moves to the other side of the song
    /// stays there.
    public static let shiftHoldSeconds = 0.25

    /// The octave shift each voiced reading is drawn with. A stretch is a run of voiced readings with no unvoiced reading,
    /// no gap, and no jump between neighbors (`PitchRuns`). Its first matched reading takes its own match's shift, and so
    /// does any matched reading that is inside, so a reading in tune is drawn in the octave it matched in. Any other
    /// matched reading asking for a different shift waits: the shift held so far stays until matched readings have asked
    /// for the same other shift for `shiftHoldSeconds` without one asking for the held shift or a third. A reading with
    /// no match holds the shift. Before the first match the shift is `initial`. Unvoiced readings have none.
    ///
    /// The start of a stretch is provisional until its shift is confirmed, by the first of a matched reading that is
    /// inside, matched readings asking for the held shift for `shiftHoldSeconds`, or the wait above ending in a switch.
    /// When the confirmation is of a different shift from the provisional one, every reading of the stretch before it,
    /// matched or not, is redrawn at the confirmed shift, so a scoop into a note from more than six semitones under
    /// isn't drawn an octave up. Once a stretch is confirmed, a later change applies from the reading where it happens
    /// and earlier readings keep theirs. A stretch that ends unconfirmed keeps its provisional shift. A reading that is
    /// inside is always drawn at its own match's shift, since the first one confirms the stretch and nothing before it
    /// was inside.
    ///
    /// A reading's shift depends only on the readings up to the one that confirms its stretch, so a window of readings
    /// sees the start of a stretch drawn in the wrong octave correct itself when the window's newest readings confirm
    /// it, within about a quarter second of a scoop starting. A stretch whose readings keep changing which shift they ask for
    /// stays unconfirmed, and its start is redrawn whenever it is confirmed. A window that starts inside a stretch
    /// starts that stretch there, so it can differ from the whole take's shifts until the stretch's next reading that is
    /// inside.
    public static func shifts(_ singer: [PitchPoint], matches: [BandMatch?], initial: Double = 0) -> [Double?] {
        var result = [Double?](repeating: nil, count: singer.count)
        var held = initial
        var previous: PitchPoint?
        var matchedInStretch = false
        var confirmed = false
        var stretchStart = 0
        var asked: (shift: Double, since: Double)?
        var agreedSince: Double?

        // Marks the stretch's shift as settled at `shift`, redrawing the readings before `index` when it differs from
        // the provisional one.
        func confirm(_ shift: Double, before index: Int) {
            if !confirmed, shift != held {
                for earlier in stretchStart..<index { result[earlier] = shift }
            }
            confirmed = true
            held = shift
            asked = nil
            agreedSince = nil
        }

        for index in 0..<singer.count {
            guard let midi = singer[index].midi else {
                previous = nil
                continue
            }
            if let before = previous, let beforeMidi = before.midi,
                PitchRuns.isGap(from: before.time, to: singer[index].time)
                    || PitchRuns.isJump(from: beforeMidi, to: midi)
            {
                previous = nil
            }
            if previous == nil {
                matchedInStretch = false
                confirmed = false
                stretchStart = index
                asked = nil
                agreedSince = nil
            }
            previous = singer[index]
            if let match = matches[index] {
                let time = singer[index].time
                if match.inside {
                    confirm(match.shift, before: index)
                    matchedInStretch = true
                } else if !matchedInStretch {
                    held = match.shift
                    matchedInStretch = true
                    agreedSince = time
                } else if match.shift == held {
                    asked = nil
                    if !confirmed {
                        let since = agreedSince ?? time
                        agreedSince = since
                        if time - since >= shiftHoldSeconds { confirm(held, before: index) }
                    }
                } else if let request = asked, request.shift == match.shift {
                    agreedSince = nil
                    if time - request.since >= shiftHoldSeconds { confirm(match.shift, before: index) }
                } else {
                    agreedSince = nil
                    asked = (match.shift, time)
                }
            }
            result[index] = held
        }
        return result
    }

    /// The trace for `singer` against `target`, both in the same time frame. Only stretches that touch `visible` are
    /// kept.
    public static func make(
        singer: [PitchPoint], target: [PitchPoint], visible: ClosedRange<Double>, hitsThrough: Double
    ) -> BandTrace {
        let line = VoicedLine(target)
        let matches = matches(singer, target: line)
        let shifts = shifts(singer, matches: matches)

        var hit = [Bool](repeating: false, count: line.count)
        for match in matches {
            guard let match, match.inside, line.times[match.target] <= hitsThrough else { continue }
            hit[match.target] = true
        }
        var hitPoints: [PitchPoint] = []
        for (index, marked) in hit.enumerated() where marked {
            hitPoints.append(PitchPoint(time: line.times[index], midi: line.midis[index]))
        }

        let bandRuns = PitchRuns.band(target)
        return BandTrace(
            band: touching(bandRuns, visible),
            hits: touching(hitRuns(PitchRuns.band(hitPoints), within: bandRuns), visible),
            singer: touching(PitchRuns.singer(singer, shifts: shifts), visible),
            matches: matches, shifts: shifts, line: line)
    }

    /// The hit stretches with how far each end is drawn. An end that is also the end of the band stretch it sits in is
    /// drawn as far as the band is, `TakeScorer.matchWindow`, so a hit there fills the band's whole end. An end in the
    /// middle of a band stretch is drawn half a song frame, where the next reading, which wasn't a hit, begins, so a
    /// short stretch off the note isn't painted as a hit.
    static func hitRuns(_ hits: [[PitchPoint]], within band: [[PitchPoint]]) -> [HitRun] {
        var starts = Set<Double>()
        var ends = Set<Double>()
        for run in band {
            if let first = run.first, let last = run.last {
                starts.insert(first.time)
                ends.insert(last.time)
            }
        }
        return hits.compactMap { run in
            guard let first = run.first, let last = run.last else { return nil }
            return HitRun(
                points: run, before: starts.contains(first.time) ? TakeScorer.matchWindow : HitRun.halfFrame,
                after: ends.contains(last.time) ? TakeScorer.matchWindow : HitRun.halfFrame)
        }
    }

    private static func touching(_ runs: [[PitchPoint]], _ visible: ClosedRange<Double>) -> [[PitchPoint]] {
        // A piece is drawn 30 ms past each end, so one just outside still reaches in.
        let margin = TakeScorer.matchWindow
        return runs.filter { run in
            guard let first = run.first, let last = run.last else { return false }
            return last.time + margin >= visible.lowerBound && first.time - margin <= visible.upperBound
        }
    }

    private static func touching(_ runs: [HitRun], _ visible: ClosedRange<Double>) -> [HitRun] {
        let margin = TakeScorer.matchWindow
        return runs.filter { run in
            guard let first = run.points.first, let last = run.points.last else { return false }
            return last.time + margin >= visible.lowerBound && first.time - margin <= visible.upperBound
        }
    }
}

/// A stretch of the song's band that the singer was inside, and how far past its first and last readings it is drawn.
public struct HitRun: Sendable, Equatable {
    /// Half of the song line's 10 ms frame: where a hit's reach ends when the band goes on past it.
    public static let halfFrame = TakeScorer.targetFrameSeconds / 2

    public var points: [PitchPoint]
    /// Seconds drawn before the first reading and after the last.
    public var before: Double
    public var after: Double

    public init(points: [PitchPoint], before: Double, after: Double) {
        self.points = points
        self.before = before
        self.after = after
    }
}

/// The shape the song's line is drawn as: a ribbon around it exactly one semitone tall, so its vertical thickness is
/// the grader's in-tune limit on both sides of the melody at every moment, however steep the melody is.
public enum BandRibbon {
    /// The ribbon's height in semitones: twice the in-tune limit.
    public static let semitones = 2 * TakeScorer.inTuneCents / 100

    /// The corners of the ribbon around `run`, in drawing order: the upper edge left to right, then the lower edge back.
    /// Each edge reaches `extend` seconds past the run at both ends, flat, so the ribbon covers where a reading can
    /// match the run's first and last notes in time. It has two corners for each reading in the run and four more.
    public static func vertices(_ run: [PitchPoint], extend: Double, _ corner: (_ time: Double, _ midi: Double) -> Void) {
        vertices(run, before: extend, after: extend, corner)
    }

    /// The same, with each end reaching its own distance: `before` past the first reading and `after` past the last.
    public static func vertices(
        _ run: [PitchPoint], before: Double, after: Double, _ corner: (_ time: Double, _ midi: Double) -> Void
    ) {
        guard let first = run.first, let last = run.last, let firstMidi = first.midi, let lastMidi = last.midi else { return }
        let half = semitones / 2
        corner(first.time - before, firstMidi + half)
        for point in run {
            if let midi = point.midi { corner(point.time, midi + half) }
        }
        corner(last.time + after, lastMidi + half)
        corner(last.time + after, lastMidi - half)
        for point in run.reversed() {
            if let midi = point.midi { corner(point.time, midi - half) }
        }
        corner(first.time - before, firstMidi - half)
    }
}
