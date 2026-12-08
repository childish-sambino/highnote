import Foundation

/// Everything one frame of the lane is drawn from, in one time frame: host seconds in the heard frame, with the
/// singer's readings already moved by the input latency and the song's by the output latency.
public struct LaneInput: Sendable {
    public var now: Double
    /// The host times at the lane's left and right edges.
    public var from: Double
    public var to: Double
    public var singer: [PitchPoint]
    public var target: [PitchPoint]

    public init(now: Double, from: Double, to: Double, singer: [PitchPoint], target: [PitchPoint]) {
        self.now = now
        self.from = from
        self.to = to
        self.singer = singer
        self.target = target
    }
}

public enum HeadState: Sendable, Equatable {
    /// Within the in-tune limit of the song's note.
    case inside
    /// Off the song's note.
    case outside
    /// No song reading beside it, so there is nothing to compare it to.
    case noMelody
}

/// The dot at the playhead for the singer's newest voiced reading.
public struct HeadDot: Sendable, Equatable {
    /// The pitch it sits at, in the octave the singer's line is drawn in (`BandTrace.shifts`): the octave of the note it
    /// matched, unless a dip between notes holds it in the octave before.
    public var midi: Double
    public var state: HeadState
    /// How far above the song's note the dot sits at that pitch, in semitones, or nil with no note to compare to.
    public var offset: Double?
    /// 1 while the reading is fresh, fading to 0 as it ages.
    public var opacity: Double

    public init(midi: Double, state: HeadState, offset: Double?, opacity: Double) {
        self.midi = midi
        self.state = state
        self.offset = offset
        self.opacity = opacity
    }
}

/// One frame of the lane, worked out from a window of readings.
public struct LaneFrame: Sendable {
    /// The most recent seconds a reading is at full strength.
    public static let headFullSeconds = 0.15
    /// A reading this old is gone.
    public static let headGoneSeconds = 0.6
    /// How far back the octave note looks.
    public static let octaveWindowSeconds = 2.0
    public static let octaveMinimumReadings = 150
    /// The share of those readings that must carry the same shift.
    public static let octaveShare = 0.8

    public var trace: BandTrace
    public var head: HeadDot?
    /// The octave shift most of the last two seconds of matched readings carry, when it isn't zero.
    public var dominantShift: Double?

    /// The work is that of the window of readings it is given: bisection lookups and passes over those readings.
    public static func make(_ input: LaneInput) -> LaneFrame {
        let trace = BandTrace.make(
            singer: input.singer, target: input.target, visible: input.from...input.to, hitsThrough: input.now)
        return LaneFrame(
            trace: trace, head: head(input, trace), dominantShift: dominantShift(input, trace))
    }

    private static func head(_ input: LaneInput, _ trace: BandTrace) -> HeadDot? {
        guard let index = input.singer.lastIndex(where: { $0.midi != nil }), let midi = input.singer[index].midi,
            let shift = trace.shifts[index]
        else { return nil }
        let age = input.now - input.singer[index].time
        guard age < headGoneSeconds else { return nil }
        let opacity = age <= headFullSeconds ? 1 : 1 - (age - headFullSeconds) / (headGoneSeconds - headFullSeconds)
        let folded = midi + shift
        guard let match = trace.matches[index] else {
            return HeadDot(midi: folded, state: .noMelody, offset: nil, opacity: opacity)
        }
        return HeadDot(
            midi: folded, state: match.inside ? .inside : .outside, offset: folded - trace.line.midis[match.target],
            opacity: opacity)
    }

    private static func dominantShift(_ input: LaneInput, _ trace: BandTrace) -> Double? {
        var counts: [Int: Int] = [:]
        var total = 0
        var index = input.singer.count - 1
        while index >= 0, input.singer[index].time >= input.now - octaveWindowSeconds {
            if let match = trace.matches[index] {
                counts[Int(match.shift.rounded()), default: 0] += 1
                total += 1
            }
            index -= 1
        }
        guard total >= octaveMinimumReadings,
            let best = counts.max(by: { $0.value < $1.value }),
            Double(best.value) >= octaveShare * Double(total), best.key != 0
        else { return nil }
        return Double(best.key)
    }
}

/// When the lane says the singer is in another octave. The note shows the first time most of the singing sits in one,
/// stays for `showSeconds`, and then doesn't show again until `reset()`, which a new take calls.
public struct OctaveNote: Sendable {
    public static let showSeconds = 6.0

    private var shownAt: Double?
    private var shift = 0.0
    private var finished = false

    public init() {}

    /// The octave shift whose note is up now, or nil when none is.
    public mutating func update(now: Double, dominantShift: Double?) -> Double? {
        if finished { return nil }
        if let shownAt {
            if now - shownAt < Self.showSeconds { return shift }
            finished = true
            return nil
        }
        guard let dominantShift, ReportCopy.octaveNote(shift: dominantShift) != nil else { return nil }
        shownAt = now
        shift = dominantShift
        return dominantShift
    }

    public mutating func reset() {
        self = OctaveNote()
    }
}

/// What the lane reads out to VoiceOver.
public enum LaneSpeech {
    public static func value(_ head: HeadDot?) -> String {
        guard let head else { return ReportCopy.laneNotHearing }
        switch head.state {
        case .noMelody: return ReportCopy.laneNoMelody
        case .inside: return ReportCopy.laneOnMelody
        case .outside: return (head.offset ?? 0) > 0 ? ReportCopy.laneAbove : ReportCopy.laneBelow
        }
    }
}
