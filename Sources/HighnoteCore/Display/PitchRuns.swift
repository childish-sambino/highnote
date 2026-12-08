import Foundation

/// Splits a pitch line into the stretches that are drawn as one piece, so no line is ever drawn across a rest, a note
/// change, or a slip of the pitch detector.
public enum PitchRuns {
    /// Readings further apart than this are not one piece.
    public static let gapSeconds = 0.015
    /// A hop this large between neighboring singer readings is a jump: the lower edge of the 10 to 14 semitone band
    /// that `SingerTracker` treats as an octave slip.
    public static let jumpSemitones = 10.0
    /// A piece shorter than this that borders a jump is a glitch and isn't drawn.
    public static let glitchReadings = 3
    /// The song's line steps rather than slides when neighboring 10 ms frames are further apart than this.
    public static let bandStepSemitones = 1.0

    /// Whether a reading at `time` is too far from the one before it, at `lastTime`, to be in the same piece.
    public static func isGap(from lastTime: Double, to time: Double) -> Bool {
        time - lastTime > gapSeconds
    }

    /// Whether the hop from `lastMidi` to `midi` between neighboring singer readings is a jump.
    public static func isJump(from lastMidi: Double, to midi: Double) -> Bool {
        abs(midi - lastMidi) >= jumpSemitones
    }

    /// The song's voiced stretches, split at unvoiced readings, at gaps in time, and at steps of over a semitone
    /// between neighboring readings. A note change then draws as two flat pieces and a slide as a slope.
    public static func band(_ points: [PitchPoint]) -> [[PitchPoint]] {
        var runs: [[PitchPoint]] = []
        var current: [PitchPoint] = []
        for point in points {
            guard let midi = point.midi else {
                if !current.isEmpty { runs.append(current) }
                current = []
                continue
            }
            if let last = current.last, let lastMidi = last.midi,
                point.time - last.time > gapSeconds || abs(midi - lastMidi) > bandStepSemitones
            {
                runs.append(current)
                current = []
            }
            current.append(point)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// The singer's voiced stretches with each reading moved by its octave shift. A stretch ends at an unvoiced
    /// reading, at a gap in time, at a jump of `jumpSemitones` or more between neighboring raw readings, and wherever
    /// the shift changes. A stretch of fewer than `glitchReadings` readings that borders a jump is dropped. `shifts`
    /// holds one entry per reading, nil for the readings that aren't drawn.
    public static func singer(_ points: [PitchPoint], shifts: [Double?]) -> [[PitchPoint]] {
        var runs: [[PitchPoint]] = []
        var current: [PitchPoint] = []
        var currentShift = 0.0
        var lastRaw = 0.0
        var lastTime = 0.0
        var startedAtJump = false

        func close(endedAtJump: Bool) {
            if !current.isEmpty, !((startedAtJump || endedAtJump) && current.count < glitchReadings) {
                runs.append(current)
            }
            current = []
            startedAtJump = false
        }

        for (index, point) in points.enumerated() {
            guard let midi = point.midi, index < shifts.count, let shift = shifts[index] else {
                close(endedAtJump: false)
                continue
            }
            if !current.isEmpty {
                if isGap(from: lastTime, to: point.time) {
                    close(endedAtJump: false)
                } else if isJump(from: lastRaw, to: midi) {
                    close(endedAtJump: true)
                    startedAtJump = true
                } else if shift != currentShift {
                    close(endedAtJump: false)
                }
            }
            currentShift = shift
            lastRaw = midi
            lastTime = point.time
            current.append(PitchPoint(time: point.time, midi: midi + shift))
        }
        close(endedAtJump: false)
        return runs
    }
}
