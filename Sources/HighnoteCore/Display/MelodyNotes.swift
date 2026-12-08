import Foundation

/// One piece of the song's line as the report plot draws it: a note, where the line holds a pitch, drawn as a flat bar
/// one semitone tall at `pitch`, or a move, where it scoops or slides between notes, drawn as a thin connector.
public struct MelodyPiece: Sendable, Equatable {
    /// The song's readings in the piece, in time order, all voiced.
    public var points: [PitchPoint]
    /// The note's pitch, nil for a move.
    public var pitch: Double?
    /// Which stretch of the song's line (`PitchRuns.band`) the piece is part of, from 0. A move is joined only to the
    /// notes of its own stretch.
    public var stretch: Int
}

/// Splits the song's line into the notes and moves the report plot draws. A note is a stretch where the line, smoothed
/// over a vibrato's cycle, holds still; its pitch is where it held. Everything between notes is a move.
public enum MelodyNotes {
    /// A note lasts at least this many 10 ms frames, and a stretch of the line shorter than this isn't drawn at all: it
    /// is a fragment of the detector's line or a piece of a slide. The shortest notes sung, sixteenths at a quick tempo,
    /// last about a tenth of a second. A note joined to its neighbors by slides needs more: its bar is only the frames
    /// within half a semitone of its pitch, so about 0.15 s of it must be held.
    public static let minimumFrames = 8
    /// The smoothed line is steady where it moves no more than this across `steadyReachFrames` on each side: half a
    /// semitone in a tenth of a second. A held note drifts slower than that, and a scoop or a slide moves faster.
    public static let steadySemitones = 0.5
    static let steadyReachFrames = 5
    /// The running median reaches this many frames each side: half of `ReportPlot.smoothingSeconds`, one vibrato cycle
    /// in all, so a held note's vibrato smooths to the note.
    static let smoothingFrames = Int((ReportPlot.smoothingSeconds / 2 / TakeScorer.targetFrameSeconds).rounded())
    /// A note's first and last frames are trimmed while they are further than this from its pitch, so a scoop into the
    /// note is a move and not part of the bar: half the bar's height, the in-tune limit.
    static let trimSemitones = TakeScorer.inTuneCents / 100
    /// Two notes of one stretch this close in pitch, with nothing between them that leaves either one's bar, are one
    /// note with a wobble in it.
    public static let mergeSemitones = 0.5
    /// Where a steady stretch wanders out of one bar, a note is the stretch near the pitch most of it is within this of:
    /// half the bar's height each way.
    static let plateauSemitones = trimSemitones / 2
    /// A note's smoothed line drifts no faster than this across its run, in semitones a second: half of what the steady
    /// test allows. A piece of a glide that is as slow as the steady test lets through is faster than this.
    static let driftSemitonesPerSecond = steadySemitones / (Double(2 * steadyReachFrames) * TakeScorer.targetFrameSeconds) / 2

    /// The pieces of the song's line `points`, in time order: each stretch of `PitchRuns.band(points)` split into notes
    /// and moves. A stretch of fewer than `minimumFrames` readings gives none.
    public static func pieces(_ points: [PitchPoint]) -> [MelodyPiece] {
        PitchRuns.band(points).enumerated().flatMap { pieces(ofStretch: $1, stretch: $0) }
    }

    static func pieces(ofStretch run: [PitchPoint], stretch: Int) -> [MelodyPiece] {
        let midis = run.compactMap(\.midi)
        let n = midis.count
        guard n >= minimumFrames, n == run.count else { return [] }
        var smoothed = [Double](repeating: 0, count: n)
        var window: [Double] = []
        window.reserveCapacity(2 * smoothingFrames + 1)
        for i in 0..<n {
            window.removeAll(keepingCapacity: true)
            window.append(contentsOf: midis[max(0, i - smoothingFrames)...min(n - 1, i + smoothingFrames)])
            window.sort()
            smoothed[i] = window[(window.count - 1) / 2]
        }
        let steady = (0..<n).map {
            abs(smoothed[min(n - 1, $0 + steadyReachFrames)] - smoothed[max(0, $0 - steadyReachFrames)]) <= steadySemitones
        }
        var notes: [(first: Int, last: Int, pitch: Double)] = []

        /// Adds frames `first...last`, which hold `pitch`, as a note: its ends are trimmed while they are further than
        /// `trimSemitones` from `pitch`, it must keep `minimumFrames`, and it joins the note before it when that is one
        /// note with a wobble in it. Notes are added in time order.
        func add(_ firstFrame: Int, _ lastFrame: Int, _ pitch: Double) {
            var first = firstFrame
            var last = lastFrame
            while first <= last, abs(midis[first] - pitch) > trimSemitones { first += 1 }
            while last >= first, abs(midis[last] - pitch) > trimSemitones { last -= 1 }
            guard last - first + 1 >= minimumFrames else { return }
            if let previous = notes.last, abs(previous.pitch - pitch) <= mergeSemitones,
                smoothed[(previous.last + 1)..<first].allSatisfy({
                    abs($0 - previous.pitch) <= trimSemitones && abs($0 - pitch) <= trimSemitones
                })
            {
                notes[notes.count - 1] = (previous.first, last, ReportPlot.lowerMedian(smoothed[previous.first...last]))
            } else {
                notes.append((first, last, pitch))
            }
        }

        /// The notes in the steady frames `a...b` whose smoothed line wanders further than a note's bar holds, as it
        /// does where two notes are joined by a glide too slow to break the stretch. The pitch the line spends most
        /// time near is a note, over the longest run around it that stays within `trimSemitones`; what is left on each
        /// side is split the same way. A run that drifts too fast is a slope and not a note.
        func split(_ a: Int, _ b: Int) {
            guard b - a + 1 >= minimumFrames else { return }
            let sorted = smoothed[a...b].sorted()
            var low = 0
            var best = (low: 0, high: 0, count: 0)
            for high in sorted.indices {
                while sorted[high] - sorted[low] > 2 * plateauSemitones { low += 1 }
                if high - low + 1 > best.count { best = (low, high, high - low + 1) }
            }
            let center = sorted[(best.low + best.high) / 2]
            var longest: (first: Int, last: Int)?
            var k = a
            while k <= b {
                guard abs(smoothed[k] - center) <= trimSemitones else {
                    k += 1
                    continue
                }
                var end = k
                while end < b, abs(smoothed[end + 1] - center) <= trimSemitones { end += 1 }
                if longest.map({ end - k > $0.last - $0.first }) ?? true { longest = (k, end) }
                k = end + 1
            }
            guard let run = longest, run.last - run.first + 1 >= minimumFrames else { return }
            split(a, run.first - 1)
            let frames = smoothed[run.first...run.last]
            let seconds = Double(frames.count) * TakeScorer.targetFrameSeconds
            if (frames.max() ?? 0) - (frames.min() ?? 0) <= driftSemitonesPerSecond * seconds {
                add(run.first, run.last, ReportPlot.lowerMedian(smoothed[run.first...run.last]))
            }
            split(run.last + 1, b)
        }

        var i = 0
        while i < n {
            guard steady[i] else {
                i += 1
                continue
            }
            var j = i
            while j + 1 < n, steady[j + 1] { j += 1 }
            let pitch = ReportPlot.lowerMedian(smoothed[i...j])
            if smoothed[i...j].allSatisfy({ abs($0 - pitch) <= trimSemitones }) {
                add(i, j, pitch)
            } else {
                split(i, j)
            }
            i = j + 1
        }
        // Moves fill every frame outside a note, as maximal stretches, in order.
        var pieces: [MelodyPiece] = []
        var next = 0
        for note in notes {
            if note.first > next {
                pieces.append(MelodyPiece(points: Array(run[next..<note.first]), pitch: nil, stretch: stretch))
            }
            pieces.append(MelodyPiece(points: Array(run[note.first...note.last]), pitch: note.pitch, stretch: stretch))
            next = note.last + 1
        }
        if next < n { pieces.append(MelodyPiece(points: Array(run[next...]), pitch: nil, stretch: stretch)) }
        return pieces
    }
}
