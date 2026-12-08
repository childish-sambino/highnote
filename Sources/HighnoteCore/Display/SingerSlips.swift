import Foundation

/// Which of the singer's readings the report plot leaves off the line as slips of the pitch detector: a short stretch
/// read an octave or a twelfth away from where the voice was, which after the octave fold lands well off the band and
/// off the line on both sides of it. The grade still counts them; only the drawn line leaves them out.
public enum SingerSlips {
    /// The longest a slip lasts, from its first reading to its last. Anything longer reads as a sung note and is drawn.
    public static let maximumSeconds = 0.5
    /// How far apart in time a slip's edge and the reading on the other side of it may be, unvoiced readings between
    /// them included.
    public static let bridgeSeconds = 0.05
    /// How far a slip is drawn, at the least, from the line on both sides of it and from the band.
    public static let farSemitones = 3.0
    /// How close, in raw semitones, the reading after a slip comes back to the one before it.
    public static let returnSemitones = 3.0

    /// One entry per reading of `singer`: true for a reading of a slip. `matches` and `shifts` are `BandTrace`'s for the
    /// same readings, and `line` is the song line the matches index into.
    ///
    /// A slip is a stretch of voiced readings that is entered and left across raw jumps of `PitchRuns.jumpSemitones` or
    /// more, each within `bridgeSeconds`, and that
    /// - lasts at most `maximumSeconds`,
    /// - has the line come back: the readings just before and just after it are within `returnSemitones` of each other,
    /// - is drawn at least `farSemitones` from the drawn readings on both sides, and
    /// - has matched readings, a median of at least `farSemitones` off the band after the fold.
    ///
    /// The jumps tell a detector's slip, which hops an octave or a twelfth, from a sung move. The last two keep what
    /// the fold puts back in place, and a stretch that lands near the song when its neighbors don't.
    public static func find(_ singer: [PitchPoint], matches: [BandMatch?], shifts: [Double?], line: VoicedLine) -> [Bool] {
        var slips = [Bool](repeating: false, count: singer.count)
        guard matches.count == singer.count, shifts.count == singer.count else { return slips }

        // The voiced readings in stretches: a reading joins the one before it when it is near in time and not a jump
        // away. A stretch that begins across a jump from a reading near in time says so.
        var stretches: [[Int]] = []
        var beganAcrossJump: [Bool] = []
        var last: Int?
        for index in singer.indices {
            guard let midi = singer[index].midi else { continue }
            defer { last = index }
            guard let previous = last, let previousMidi = singer[previous].midi else {
                stretches.append([index])
                beganAcrossJump.append(false)
                continue
            }
            let near = singer[index].time - singer[previous].time <= bridgeSeconds
            let jump = abs(midi - previousMidi) >= PitchRuns.jumpSemitones
            if near && !jump {
                stretches[stretches.count - 1].append(index)
            } else {
                stretches.append([index])
                beganAcrossJump.append(near && jump)
            }
        }
        guard stretches.count >= 3 else { return slips }

        func drawn(_ index: Int) -> Double { (singer[index].midi ?? 0) + (shifts[index] ?? 0) }
        for k in 1..<(stretches.count - 1) where beganAcrossJump[k] && beganAcrossJump[k + 1] {
            let slip = stretches[k]
            guard let first = slip.first, let end = slip.last, let before = stretches[k - 1].last,
                let after = stretches[k + 1].first,
                let beforeMidi = singer[before].midi, let afterMidi = singer[after].midi
            else { continue }
            guard singer[end].time - singer[first].time <= maximumSeconds,
                abs(beforeMidi - afterMidi) <= returnSemitones
            else { continue }
            let drawnMedian = ReportPlot.lowerMedian(slip.map(drawn)[...])
            guard abs(drawnMedian - drawn(before)) >= farSemitones, abs(drawnMedian - drawn(after)) >= farSemitones
            else { continue }
            let offsets = slip.compactMap { index -> Double? in
                guard let match = matches[index], let midi = singer[index].midi else { return nil }
                return abs(midi + match.shift - line.midis[match.target])
            }
            guard !offsets.isEmpty, ReportPlot.lowerMedian(offsets[...]) >= farSemitones else { continue }
            for index in slip { slips[index] = true }
        }
        return slips
    }
}
