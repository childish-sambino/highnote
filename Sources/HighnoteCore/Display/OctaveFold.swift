import Foundation

/// The voiced readings of a pitch line, sorted by time, with the one matcher that the grader and the display share.
public struct VoicedLine: Sendable {
    public let times: [Double]
    public let midis: [Double]

    /// The voiced points of `points`, which are sorted by time.
    public init(_ points: [PitchPoint]) {
        var times: [Double] = []
        var midis: [Double] = []
        times.reserveCapacity(points.count)
        midis.reserveCapacity(points.count)
        for point in points {
            guard let midi = point.midi else { continue }
            times.append(point.time)
            midis.append(midi)
        }
        self.times = times
        self.midis = midis
    }

    /// The voiced points of `songPoints`, which are sorted by song time.
    public init(songPoints: [SongPoint]) {
        var times: [Double] = []
        var midis: [Double] = []
        times.reserveCapacity(songPoints.count)
        midis.reserveCapacity(songPoints.count)
        for point in songPoints {
            guard let midi = point.midi else { continue }
            times.append(point.song)
            midis.append(midi)
        }
        self.times = times
        self.midis = midis
    }

    public var count: Int { times.count }

    /// The index of the voiced reading nearest `time` by bisection, when it is within `window`. A tie goes to the
    /// earlier reading, as `TakeScorer` has always matched.
    public func nearest(to time: Double, within window: Double = TakeScorer.matchWindow) -> Int? {
        var low = 0
        var high = times.count
        while low < high {
            let mid = (low + high) / 2
            if times[mid] < time { low = mid + 1 } else { high = mid }
        }
        let index: Int
        switch (low > 0, low < times.count) {
        case (false, false): return nil
        case (true, false): index = low - 1
        case (false, true): index = low
        case (true, true): index = time - times[low - 1] <= times[low] - time ? low - 1 : low
        }
        return abs(times[index] - time) <= window ? index : nil
    }
}

/// Which octave a reading is drawn in, by the grader's own rule: a note an octave or two away from the song's counts as
/// on pitch, so the lane draws it there too.
public enum OctaveFold {
    /// The whole octaves, in semitones, that move `midi` into the octave nearest `target`, as `TakeScorer.fold` does.
    public static func shift(_ midi: Double, toward target: Double) -> Double {
        shiftAndInside(midi, toward: target).shift
    }

    /// Whether `midi` is within the grader's in-tune limit of `target`, octaves folded.
    public static func isInside(_ midi: Double, target: Double) -> Bool {
        shiftAndInside(midi, toward: target).inside
    }

    /// Both answers from one fold of the offset, for the lane's per-reading pass.
    static func shiftAndInside(_ midi: Double, toward target: Double) -> (shift: Double, inside: Bool) {
        let cents = (midi - target) * 100
        let folded = TakeScorer.fold(cents)
        return (((folded - cents) / 1200).rounded() * 12, abs(folded) <= TakeScorer.inTuneCents)
    }
}

/// How one singer reading lines up with the song: the voiced song reading it matched, the octave shift that moves it
/// next to that reading, and whether it is inside the in-tune limit there.
public struct BandMatch: Sendable, Equatable {
    /// The index of the matched reading in the song's `VoicedLine`.
    public var target: Int
    public var shift: Double
    public var inside: Bool

    public init(target: Int, shift: Double, inside: Bool) {
        self.target = target
        self.shift = shift
        self.inside = inside
    }
}
