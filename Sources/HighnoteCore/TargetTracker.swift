import Foundation
import Synchronization

public enum TargetTrackerError: Error, CustomStringConvertible {
    case unsupportedFormat
    case noResampler
    case noCapture

    public var description: String {
        switch self {
        case .unsupportedFormat: "the tap's audio isn't 32-bit float"
        case .noResampler: "can't resample the tap's audio to 16 kHz"
        case .noCapture: "can't keep the tap's audio at its sample rate"
        }
    }
}

/// Reads the song's vocal melody from the tapped mix. The tap's IO block only copies audio into rings: a mono
/// downmix, and when a run keeps the song's audio, a stereo copy too. A 50 ms timer on `queue` drains the downmix,
/// runs the front end and the model, and appends target points to the history, and drains the stereo copy into the
/// run's `TapCapture`.
public final class TargetTracker: @unchecked Sendable {
    public static let defaultVoicingThreshold = 0.03
    /// How much stereo audio the capture's ring holds between two drains, which come every 50 ms.
    static let stereoRingSeconds = 8.0

    public struct Stats: Sendable, Equatable {
        public var inferenceMilliseconds: Double?
        public var newestTargetTime: Double?
        public var tapLooksSilent: Bool
        public var tapping: Bool
        /// The host time of the current tap segment's first sample.
        public var segmentStartHostTime: Double?
        /// The host time one past the newest tap sample read.
        public var newestTapHostTime: Double?
        /// How long the current tap segment stayed exactly zero before its first nonzero sample.
        public var leadingZeroSeconds: Double?

        public init(
            inferenceMilliseconds: Double? = nil, newestTargetTime: Double? = nil, tapLooksSilent: Bool = false,
            tapping: Bool = false, segmentStartHostTime: Double? = nil, newestTapHostTime: Double? = nil,
            leadingZeroSeconds: Double? = nil
        ) {
            self.inferenceMilliseconds = inferenceMilliseconds
            self.newestTargetTime = newestTargetTime
            self.tapLooksSilent = tapLooksSilent
            self.tapping = tapping
            self.segmentStartHostTime = segmentStartHostTime
            self.newestTapHostTime = newestTapHostTime
            self.leadingZeroSeconds = leadingZeroSeconds
        }
    }

    private let history: PitchHistory
    private let voicingThreshold: Double
    private let queue = DispatchQueue(label: "highnote.target", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "highnote.target.io", qos: .userInteractive)
    private let statsLock = Mutex(Stats())

    /// The stereo audio of the run, kept only when the run asked for it.
    private let captureLock = Mutex<TapCapture?>(nil)

    // Touched only on `queue`.
    private var stereo: SampleRing?
    private var model: RMVPEModel?
    private var feed: TargetAudioFeed?
    private var schedule = TargetSchedule()
    private var lastSegmentID = 0
    private var durations: [Double] = []
    private let melFrontEnd = MelFrontEnd()
    private var silentRate = 48_000.0

    // Touched only from the main thread.
    private var tap: ProcessTap?
    private var timer: DispatchSourceTimer?

    public var stats: Stats { statsLock.withLock { $0 } }

    public init(history: PitchHistory, voicingThreshold: Double = TargetTracker.defaultVoicingThreshold) {
        self.history = history
        self.voicingThreshold = voicingThreshold
    }

    /// Loads the model on the tracker's queue, where it stays.
    public func loadModel(url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    self.model = try RMVPEModel(url: url)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The audio of the running tap, or of the last one until `takeCapture` hands it over.
    public var capture: TapCapture? { captureLock.withLock { $0 } }

    /// Hands over the capture and forgets it, so the tracker never keeps song audio after a run.
    public func takeCapture() -> TapCapture? {
        captureLock.withLock { held in
            defer { held = nil }
            return held
        }
    }

    /// Opens the tap. A muted tap silences the processes' own output while the tap is open. With `capture`, the
    /// tap's stereo audio is also kept in memory, in a `TapCapture` at the tap's rate.
    public func start(processes: [UInt32], muted: Bool = false, capture: Bool = false) throws {
        stop()
        captureLock.withLock { $0 = nil }
        let tap = try ProcessTap(processes: processes, muted: muted)
        guard tap.format.commonFormat == .pcmFormatFloat32 else {
            tap.stop()
            throw TargetTrackerError.unsupportedFormat
        }
        let rate = tap.format.sampleRate
        let ring = SampleRing(capacity: Int(rate * 2), sampleRate: rate)
        guard let newFeed = TargetAudioFeed(ring: ring) else {
            tap.stop()
            throw TargetTrackerError.noResampler
        }
        let newCapture = capture ? TapCapture(sampleRate: rate) : nil
        if capture && newCapture == nil {
            tap.stop()
            throw TargetTrackerError.noCapture
        }
        let newStereo = newCapture.map { _ in SampleRing(capacity: Int(rate * Self.stereoRingSeconds), sampleRate: rate, channels: 2) }
        queue.sync {
            feed = newFeed
            stereo = newStereo
            silentRate = rate
            schedule = TargetSchedule()
            lastSegmentID = 0
            durations = []
        }
        do {
            try tap.start(aggregateName: "Highnote", queue: ioQueue, ioBlock: Self.makeIOBlock(ring: ring, stereo: newStereo))
        } catch {
            tap.stop()
            queue.sync {
                feed = nil
                stereo = nil
            }
            throw error
        }
        self.tap = tap
        captureLock.withLock { $0 = newCapture }
        statsLock.withLock { $0 = Stats(tapping: true) }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        tap?.stop()
        tap = nil
        // The tap's last audio is in the ring, and the capture takes it before the ring goes.
        queue.sync {
            if let stereo { capture?.drain(from: stereo) }
            feed = nil
            stereo = nil
        }
        statsLock.withLock { $0.tapping = false }
    }

    /// Built in a static method so the closure doesn't capture the tracker, and runs on the tap's IO queue. It
    /// allocates nothing and takes only the rings' own locks.
    static func makeIOBlock(ring: SampleRing, stereo: SampleRing?) -> ProcessTap.IOBlock {
        { list, time in
            let host = HostClock.seconds(time)
            ring.writeDownmix(list, hostTime: host)
            stereo?.writeStereo(list, hostTime: host)
        }
    }

    private func tick() {
        if let stereo { capture?.drain(from: stereo) }
        guard let feed, let model, feed.update() else { return }
        if feed.segmentID != lastSegmentID {
            lastSegmentID = feed.segmentID
            schedule.reset()
        }
        let silent = feed.silentInputSamples >= Int(3 * silentRate)
        let segmentStart = feed.segmentStartHostTime
        let newestTap = feed.newestInputHostTime
        let leadingZeros = feed.leadingZeroSeconds
        statsLock.withLock {
            $0.tapLooksSilent = silent
            $0.segmentStartHostTime = segmentStart
            $0.newestTapHostTime = newestTap
            $0.leadingZeroSeconds = leadingZeros
        }

        let (samples, end) = feed.alignedWindow()
        let publish = schedule.framesToPublish(windowEnd: end)
        guard !publish.isEmpty else { return }

        let started = DispatchTime.now().uptimeNanoseconds
        let salience: [Float]
        do {
            salience = try model.salience(logMel: melFrontEnd.logMel(samples))
        } catch {
            return
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6

        let points = salience.withUnsafeBufferPointer { all in
            publish.map { frame, center in
                let row = UnsafeBufferPointer(rebasing: all[(frame * SalienceDecoder.bins)..<((frame + 1) * SalienceDecoder.bins)])
                let midi = SalienceDecoder.hz(row, threshold: voicingThreshold).map { SalienceDecoder.midi(hz: $0) }
                return PitchPoint(time: feed.hostTime(ofSegmentSample: center), midi: midi)
            }
        }
        history.appendTarget(points)

        durations.append(elapsed)
        if durations.count > 20 { durations.removeFirst(durations.count - 20) }
        let median = durations.sorted()[durations.count / 2]
        let newest = points.last?.time
        statsLock.withLock {
            $0.inferenceMilliseconds = median
            if let newest { $0.newestTargetTime = newest }
        }
    }
}
