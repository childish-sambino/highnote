import Foundation

/// Turns a mic stream into pitch points, one per hop, each stamped at the center of the window it came from.
public struct SingerTracker: Sendable {
    public let sampleRate: Double
    public let windowSize: Int
    public let hop: Int
    /// The clarity a note needs to start.
    public var minimumClarity = 0.8
    /// The clarity a note needs to carry on, once started, at about the pitch it had. Lower than the starting
    /// gate so room noise under a held note doesn't chop it up.
    public var continuingClarity = 0.5
    /// How far the pitch may move in one hop and still count as the same note carrying on, in semitones.
    public var continuitySemitones = 1.5
    /// How many unvoiced hops a note's pitch is remembered for, so a short dropout rejoins it.
    public var holdHops = 10
    /// Keeps only the band a sung pitch and its first harmonics live in before looking for the pitch, so
    /// rumble below and hiss above don't count against the note's clarity.
    public var bandLimited = true
    public var minimumRMS: Float = 0.003

    /// Counts since the last `takeDiagnostics()`, for reading back why the line broke up or jumped.
    public struct Diagnostics: Sendable, Equatable {
        public var windows = 0
        /// Windows under the level gate.
        public var tooQuiet = 0
        /// Windows loud enough to read but with no clear pitch.
        public var unclear = 0
        public var unclearClaritySum = 0.0
        public var voiced = 0
        /// Back-to-back voiced windows 10 to 14 semitones apart, which a voice can't do in one hop.
        public var octaveJumps = 0
        public var peakRMS: Float = 0
        /// The quietest window, which is the room on its own whenever the singer pauses.
        public var floorRMS = Float.infinity

        public init() {}

        public mutating func add(_ other: Diagnostics) {
            windows += other.windows
            tooQuiet += other.tooQuiet
            unclear += other.unclear
            unclearClaritySum += other.unclearClaritySum
            voiced += other.voiced
            octaveJumps += other.octaveJumps
            peakRMS = max(peakRMS, other.peakRMS)
            floorRMS = min(floorRMS, other.floorRMS)
        }
    }

    private var diagnostics = Diagnostics()
    private var lastRawMidi: Double?
    private var highPass: Biquad
    private var lowPass: Biquad
    private var heldMidi: Double?
    private var heldFor = 0
    private var detector: McLeodPitch
    private var tail: [Float] = []
    private var streamCount = 0
    private var nextWindowEnd: Int
    private var voiced: [PitchPoint] = []

    public var keyMaximumRatio: Double {
        get { detector.keyMaximumRatio }
        set { detector.keyMaximumRatio = newValue }
    }

    public init(sampleRate: Double, windowSize: Int? = nil) {
        self.sampleRate = sampleRate
        self.windowSize = windowSize ?? (sampleRate <= 50_000 ? 2048 : 4096)
        hop = (sampleRate <= 50_000 ? 2048 : 4096) / 8
        detector = McLeodPitch(sampleRate: sampleRate, windowSize: self.windowSize)
        nextWindowEnd = self.windowSize
        highPass = Biquad.highPass(cutoff: 70, sampleRate: sampleRate)
        lowPass = Biquad.lowPass(cutoff: 2000, sampleRate: sampleRate)
    }

    public mutating func reset() {
        tail.removeAll(keepingCapacity: true)
        streamCount = 0
        nextWindowEnd = windowSize
        voiced.removeAll()
        lastRawMidi = nil
        heldMidi = nil
        heldFor = 0
        highPass.reset()
        lowPass.reset()
    }

    public mutating func takeDiagnostics() -> Diagnostics {
        defer { diagnostics = Diagnostics() }
        return diagnostics
    }

    /// `startTime` is the host time of `samples[0]`. Calls must be contiguous until `reset()`.
    public mutating func process(_ samples: [Float], startTime: Double) -> [PitchPoint] {
        let callStart = streamCount
        let base = streamCount - tail.count
        let all = tail + (bandLimited ? samples.map { lowPass.process(highPass.process($0)) } : samples)
        streamCount += samples.count

        var points: [PitchPoint] = []
        while nextWindowEnd <= streamCount {
            let end = nextWindowEnd
            nextWindowEnd += hop
            let time = startTime + Double((end - windowSize / 2) - callStart) / sampleRate
            let window = all[(end - windowSize - base)..<(end - base)]
            let point = window.withUnsafeBufferPointer { analyze($0, time: time) }
            if let point { points.append(point) }
        }
        tail = Array(all.suffix(windowSize))
        return points
    }

    private mutating func analyze(_ window: UnsafeBufferPointer<Float>, time: Double) -> PitchPoint? {
        var sum: Float = 0
        for v in window { sum += v * v }
        let rms = (sum / Float(window.count)).squareRoot()
        diagnostics.windows += 1
        diagnostics.peakRMS = max(diagnostics.peakRMS, rms)
        diagnostics.floorRMS = min(diagnostics.floorRMS, rms)
        guard rms >= minimumRMS else {
            diagnostics.tooQuiet += 1
            return unvoiced(at: time)
        }
        // The candidate nearest the note already sounding wins when it is nearly as clear as the clearest one.
        // That keeps a held note on its octave and lets it through at a lower clarity than a new note needs.
        let analysis = detector.analyze(window)
        var estimate = analysis.chosen
        var gate = minimumClarity
        if let heldMidi {
            let tallest = analysis.candidates.map(\.clarity).max() ?? 0
            let near = analysis.candidates
                .filter { abs(Self.midi($0.hz) - heldMidi) <= continuitySemitones }
                .max { $0.clarity < $1.clarity }
            if let near, near.clarity >= 0.8 * tallest {
                estimate = near
                gate = continuingClarity
            }
        }
        guard let estimate, estimate.clarity >= gate else {
            diagnostics.unclear += 1
            diagnostics.unclearClaritySum += estimate?.clarity ?? 0
            return unvoiced(at: time)
        }
        let midi = Self.midi(estimate.hz)
        diagnostics.voiced += 1
        if let lastRawMidi, (10...14).contains(abs(midi - lastRawMidi)) { diagnostics.octaveJumps += 1 }
        lastRawMidi = midi
        heldMidi = midi
        heldFor = 0

        // A note's first reading shows at once. After that each reading is the median of itself and its two
        // neighbors, which needs the next window, so the line runs one hop behind with every time kept exact.
        voiced.append(PitchPoint(time: time, midi: midi))
        if voiced.count > 3 { voiced.removeFirst() }
        switch voiced.count {
        case 1: return voiced[0]
        case 2: return nil
        default: return PitchPoint(time: voiced[1].time, midi: voiced.map { $0.midi! }.sorted()[1])
        }
    }

    private static func midi(_ hz: Double) -> Double { 69 + 12 * log2(hz / 440) }

    private mutating func unvoiced(at time: Double) -> PitchPoint {
        voiced.removeAll()
        lastRawMidi = nil
        heldFor += 1
        if heldFor > holdHops { heldMidi = nil }
        return PitchPoint(time: time, midi: nil)
    }
}

/// A second-order Butterworth filter section.
struct Biquad: Sendable {
    private let b0, b1, b2, a1, a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    static func lowPass(cutoff: Double, sampleRate: Double) -> Biquad {
        let (cosine, alpha) = terms(cutoff: cutoff, sampleRate: sampleRate)
        return Biquad(b: [(1 - cosine) / 2, 1 - cosine, (1 - cosine) / 2], a: [1 + alpha, -2 * cosine, 1 - alpha])
    }

    static func highPass(cutoff: Double, sampleRate: Double) -> Biquad {
        let (cosine, alpha) = terms(cutoff: cutoff, sampleRate: sampleRate)
        return Biquad(b: [(1 + cosine) / 2, -(1 + cosine), (1 + cosine) / 2], a: [1 + alpha, -2 * cosine, 1 - alpha])
    }

    private static func terms(cutoff: Double, sampleRate: Double) -> (cosine: Double, alpha: Double) {
        let omega = 2 * Double.pi * cutoff / sampleRate
        return (cos(omega), sin(omega) / 2.0.squareRoot())
    }

    private init(b: [Double], a: [Double]) {
        b0 = Float(b[0] / a[0])
        b1 = Float(b[1] / a[0])
        b2 = Float(b[2] / a[0])
        a1 = Float(a[1] / a[0])
        a2 = Float(a[2] / a[0])
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }
}
