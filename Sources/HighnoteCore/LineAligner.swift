import Foundation

/// Where a run's pitch line best lines up with a song's learned melody.
public struct Alignment: Sendable, Equatable {
    /// Seconds. The learned melody's song time is the line's song time plus `lag`.
    public var lag: Double
    /// How many of the line's readings the match was scored on.
    public var frames: Int
    /// The mean offset in cents at `lag`, with each reading's offset folded to the nearest octave and capped.
    public var cents: Double
    /// How much worse the best match more than 30 ms away is, in cents. A small margin means two lags fit about equally
    /// well, so neither can be trusted.
    public var margin: Double
}

/// Finds the shift in song time between a run's own pitch line and the learned melody, by trying every lag from -200
/// ms to +200 ms.
public enum LineAligner {
    public static let range = 0.2
    public static let minimumMargin = 5.0
    /// A lag this far from the best one counts as a different answer when the margin is measured.
    public static let separation = 0.03
    public static let capCents = 200.0
    private static let coarseStep = 0.002
    private static let fineStep = 0.001
    /// The best lag can't be this close to the edge of the range, where the true one may lie beyond it.
    private static let edge = 0.19

    /// The lag that puts `line`'s voiced readings with `from <= song < to` on the learned melody, or nil when no lag
    /// can be trusted: fewer than `minimumFrames` readings land on learned voiced frames, the best lag is at the edge
    /// of the range, or another lag more than 30 ms away fits within 5 cents of it.
    ///
    /// The cost of a lag `L` is the mean over readings of `min(|fold((a - b) * 100)|, 200)`, where `a` is the
    /// reading's midi note and `b` is the melody's note at `song + L`, interpolated linearly between its two
    /// neighboring frames, and both frames must be learned and voiced at `threshold`. Stored song time = line song
    /// time + lag.
    public static func align(
        _ line: [SongPoint], to melody: LearnedMelody, threshold: Double, from: Double, to: Double, minimumFrames: Int
    ) -> Alignment? {
        guard from.isFinite, to.isFinite, from < to, threshold.isFinite else { return nil }
        let readings = line.compactMap { point -> (song: Double, midi: Double)? in
            guard point.song.isFinite, point.song >= from, point.song < to, let midi = point.midi, midi.isFinite
            else { return nil }
            return (point.song, midi)
        }
        guard readings.count >= minimumFrames, let earliest = readings.map(\.song).min(),
            let latest = readings.map(\.song).max()
        else { return nil }

        // The melody's voiced frames over everything the lags can reach, NaN where a frame is unlearned or unvoiced.
        let frameSeconds = MelodyLine.frameSeconds
        guard let low = Numeric.int((earliest - range) / frameSeconds, .down),
            let high = Numeric.int((latest + range) / frameSeconds, .up)
        else { return nil }
        let base = max(low - 1, 0)
        let top = min(high + 2, melody.frames.count)
        guard base < top else { return nil }
        var stored = [Double](repeating: .nan, count: top - base)
        for span in melody.learned {
            let frames = melody.frameRange(of: span)
            let lower = max(frames.lowerBound, base)
            let upper = min(frames.upperBound, top)
            guard lower < upper else { continue }
            for k in lower..<upper {
                if let frame = melody.frames[k], frame.peak > threshold { stored[k - base] = frame.midi }
            }
        }

        func cost(_ lag: Double) -> (mean: Double, count: Int)? {
            var sum = 0.0
            var count = 0
            for reading in readings {
                let position = (reading.song + lag) / frameSeconds
                let k = Int(position.rounded(.down))
                let index = k - base
                guard index >= 0, index + 1 < stored.count else { continue }
                let a = stored[index]
                let b = stored[index + 1]
                guard !a.isNaN, !b.isNaN else { continue }
                let fraction = position - Double(k)
                let note = a + (b - a) * fraction
                sum += min(abs(TakeScorer.fold((reading.midi - note) * 100)), capCents)
                count += 1
            }
            return count >= minimumFrames ? (sum / Double(count), count) : nil
        }

        let steps = Int((range / coarseStep).rounded())
        var coarse: [(lag: Double, cost: Double)] = []
        for i in -steps...steps {
            let lag = Double(i) * coarseStep
            if let result = cost(lag) { coarse.append((lag, result.mean)) }
        }
        guard var best = coarse.min(by: { ($0.cost, abs($0.lag)) < ($1.cost, abs($1.lag)) }) else { return nil }
        let bestCoarse = best
        for lag in [bestCoarse.lag - fineStep, bestCoarse.lag + fineStep] {
            if let result = cost(lag), result.mean < best.cost { best = (lag, result.mean) }
        }
        guard abs(best.lag) <= edge, let counted = cost(best.lag) else { return nil }
        guard let rival = coarse.filter({ abs($0.lag - best.lag) > separation }).map(\.cost).min() else { return nil }
        let margin = rival - best.cost
        guard margin >= minimumMargin else { return nil }
        return Alignment(lag: best.lag, frames: counted.count, cents: best.cost, margin: margin)
    }
}
