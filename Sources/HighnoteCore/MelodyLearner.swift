import Foundation
import Observation
import Synchronization
import os

/// The audio a run heard, which the learner learns from. The capture stays in memory until the learner is done
/// with it and is never written to disk.
public struct HeardAudio: Sendable {
    public var capture: TapCapture?
    public var clock: SongClock
    /// The stretch of the song the capture heard well, in the run's song time.
    public var usable: SongSpan

    public init(capture: TapCapture?, clock: SongClock, usable: SongSpan) {
        self.capture = capture
        self.clock = clock
        self.usable = usable
    }
}

/// How far learning has got.
public struct LearningProgress: Sendable, Equatable {
    public var storageID: String
    /// The share of the excerpts waiting or being processed that are done, from 0 to 1.
    public var fraction: Double
    /// The audio came from a take that was sung, rather than from a silent listen.
    public var fromTake: Bool
    /// The stretches of the song whose excerpts haven't finished.
    public var pending: [SongSpan]

    public init(storageID: String, fraction: Double, fromTake: Bool, pending: [SongSpan]) {
        self.storageID = storageID
        self.fraction = fraction
        self.fromTake = fromTake
        self.pending = pending
    }
}

/// An excerpt of a run's audio as the extractor gets it.
public struct ExcerptAudio: Sendable {
    public var left: [Float]
    public var right: [Float]
    public var rate: Double
    /// Where the first sample falls in the run's song time. The real extractor ignores it, and a stub can use it.
    public var startSong: Double

    public init(left: [Float], right: [Float], rate: Double, startSong: Double) {
        self.left = left
        self.right = right
        self.rate = rate
        self.startSong = startSong
    }
}

/// What a take controller needs from whatever learns songs.
@MainActor
public protocol MelodyLearning: AnyObject {
    /// The vocal model and the pitch model are both installed.
    var canLearn: Bool { get }
    /// Starts the download when the vocal model is missing.
    func requestModel()
    /// Loads the models on the worker when they aren't loaded, so the run that needs them hides the cost. Every run
    /// that calls this ends with `learn` or `runEnded`.
    func prepare()
    /// A run that called `prepare` ended without handing the learner anything to learn. The learner lets go of what
    /// `prepare` loaded once nothing else is waiting.
    func runEnded()
    /// How far learning has got on a song, while excerpts of it are waiting or running.
    func progress(for storageID: String) -> LearningProgress?
    func loadMelody(for track: TrackInfo) async -> MelodyLoad
    /// Learns from what a run heard. Every part of `toLearn` inside `heard.usable` is cut into excerpts. The call
    /// closes the run, so the learner lets go of its capture, even when it can't learn or has nothing to learn.
    func learn(_ heard: HeardAudio, toLearn: [SongSpan], track: TrackInfo, alignment: Double, fromTake: Bool)
    /// Learns what a first listen has heard so far, without waiting for it to end. The run's song time is the
    /// stored song's.
    func learnSoFar(_ heard: HeardAudio, track: TrackInfo)
    /// While yielding, the learner holds between model calls, so a take has the machine to itself.
    func setYielding(_ yielding: Bool)
    /// Called on the main actor with a song's melody and the stretches that were just learned.
    var onLearned: ((TrackInfo, LearnedMelody, [SongSpan]) -> Void)? { get set }
}

/// Learns each song's melody: separates the vocal from the audio a run heard, reads its pitch, and stores the line.
///
/// The models live on one worker queue, and one excerpt is processed at a time. Each finished excerpt is merged into
/// the song's melody and saved before the next starts, so a quit loses only what hadn't been processed.
@MainActor
@Observable
public final class MelodyLearner: MelodyLearning {
    private nonisolated static let logger = Logger(subsystem: "io.github.childish-sambino.highnote", category: "learning")

    public private(set) var modelStatus: VocalModelStatus
    /// How far learning has got on each song that has excerpts waiting or running, by storage ID.
    public private(set) var progressBySong: [String: LearningProgress] = [:]

    @ObservationIgnored public var onLearned: ((TrackInfo, LearnedMelody, [SongSpan]) -> Void)?

    /// One run's audio and what the learner has taken from it.
    private final class Run {
        let capture: TapCapture
        let clock: SongClock
        let track: TrackInfo
        var alignment = 0.0
        var fromTake: Bool
        /// A first listen is still adding audio, so the run isn't over.
        var open: Bool
        /// The audio spans already handed to the worker.
        var submitted: [SongSpan] = []
        var pending = 0

        init(capture: TapCapture, clock: SongClock, track: TrackInfo, fromTake: Bool, open: Bool) {
            self.capture = capture
            self.clock = clock
            self.track = track
            self.fromTake = fromTake
            self.open = open
        }
    }

    private struct Wave {
        var total = 0
        var done = 0
    }

    private struct Job {
        var run: Run
        var excerpt: Excerpt
        var alignment: Double
    }

    @ObservationIgnored private let store: SongHistoryStore
    @ObservationIgnored private let downloader: ModelDownloader
    @ObservationIgnored private let threshold: Double
    @ObservationIgnored private let extract: (@Sendable (ExcerptAudio, () -> Bool) throws -> [MelodyFrame?])?
    @ObservationIgnored private let releaseDelay: Double
    @ObservationIgnored private let idleSleep: @Sendable (Double) async -> Void
    @ObservationIgnored let worker: LearningWorker
    @ObservationIgnored private let pitchModelInstalled: Bool
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "highnote.melody.save", qos: .utility)
    @ObservationIgnored private var cache: [String: LearnedMelody] = [:]
    /// Songs whose melody file exists but couldn't be read. Nothing is learned or saved for them this session, so
    /// the file isn't replaced.
    @ObservationIgnored private var unreadable: Set<String> = []
    @ObservationIgnored private var runs: [ObjectIdentifier: Run] = [:]
    @ObservationIgnored private var jobs: [Job] = []
    @ObservationIgnored private var current: Job?
    @ObservationIgnored private var pumping = false
    /// How many excerpts of each song were handed over since it last had none waiting, and how many are done.
    @ObservationIgnored private var waves: [String: Wave] = [:]
    @ObservationIgnored private var idleRelease: Task<Void, Never>?
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    /// `extract` stands in for the models, so a test can run the learner without them. It is called on the worker
    /// queue, and `releaseSeparator` stands in for letting go of the vocal model. `releaseDelay` is how long the
    /// learner stays idle before it releases the vocal model, and `idleSleep` is how it waits.
    public init(
        store: SongHistoryStore, downloader: ModelDownloader, threshold: Double = MelodyLine.threshold,
        extract: (@Sendable (ExcerptAudio, () -> Bool) throws -> [MelodyFrame?])? = nil,
        releaseSeparator: (@Sendable () -> Void)? = nil, releaseDelay: Double = 2,
        idleSleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        log: (@Sendable (OSLogType, String) -> Void)? = nil
    ) {
        self.store = store
        self.downloader = downloader
        self.threshold = threshold
        self.extract = extract
        self.releaseDelay = releaseDelay
        self.idleSleep = idleSleep
        pitchModelInstalled = FileManager.default.fileExists(atPath: RMVPEModel.installedURL.path)
        let write = log ?? { level, text in Self.logger.log(level: level, "\(text, privacy: .public)") }
        worker = LearningWorker(extract: extract, release: releaseSeparator, log: write)
        modelStatus =
            extract != nil || FileManager.default.fileExists(atPath: VocalModelPin.installedURL.path) ? .ready : .missing
    }

    public var canLearn: Bool {
        modelStatus == .ready && (extract != nil || pitchModelInstalled)
    }

    // MARK: Model

    public func requestModel() {
        switch modelStatus {
        case .missing, .failed(.network), .failed(.checksum): break
        default: return
        }
        modelStatus = .downloading(received: 0)
        let downloader = downloader
        Task.detached { [weak self] in
            let failure = await downloader.run { received in
                Task { @MainActor in self?.downloaded(received) }
            }
            await self?.downloadFinished(failure)
        }
    }

    private func downloaded(_ received: Int64) {
        guard case .downloading = modelStatus else { return }
        modelStatus = received >= VocalModelPin.size ? .installing : .downloading(received: received)
    }

    private func downloadFinished(_ failure: VocalModelFailure?) {
        modelStatus = failure.map { .failed($0) } ?? .ready
    }

    public func prepare() {
        cancelIdleRelease()
        guard canLearn, extract == nil else { return }
        let worker = worker
        Task { [weak self] in
            if let code = await worker.load() { self?.loadFailed(code) }
        }
    }

    func loadFailed(_ code: Int) {
        modelStatus = .failed(.load(code))
    }

    public func runEnded() {
        scheduleIdleRelease()
    }

    public func setYielding(_ yielding: Bool) {
        worker.setYielding(yielding)
    }

    public func progress(for storageID: String) -> LearningProgress? {
        progressBySong[storageID]
    }

    // MARK: Melodies

    public func loadMelody(for track: TrackInfo) async -> MelodyLoad {
        let id = track.storageID
        if unreadable.contains(id) { return .unreadable }
        if let cached = cache[id] { return .found(cached) }
        let store = store
        let loaded = await Task.detached { store.readMelody(track) }.value
        // A merge that landed while the file was read is newer than the file.
        if let cached = cache[id] { return .found(cached) }
        switch loaded {
        case .found(let melody): cache[id] = melody
        case .unreadable: unreadable.insert(id)
        case .missing: break
        }
        return loaded
    }

    // MARK: Learning

    public func learnSoFar(_ heard: HeardAudio, track: TrackInfo) {
        guard canLearn, let run = run(for: heard, track: track, fromTake: false, open: true) else { return }
        let excerpts = ExcerptPlan.ready(ExcerptPlan.excerpts(toLearn: [heard.usable], usable: heard.usable))
        submit(excerpts, to: run)
    }

    public func learn(_ heard: HeardAudio, toLearn: [SongSpan], track: TrackInfo, alignment: Double, fromTake: Bool) {
        // A run that is open is closed whatever the learner can do now, so its capture is let go.
        guard let run = run(for: heard, track: track, fromTake: fromTake, open: false) else {
            scheduleIdleRelease()
            return
        }
        run.open = false
        run.alignment = alignment.isFinite ? alignment : 0
        run.fromTake = fromTake
        if canLearn { submit(ExcerptPlan.excerpts(toLearn: toLearn, usable: heard.usable), to: run) }
        finishIfDone(run)
    }

    /// The run a capture belongs to, started when this is the first call for it, unless nothing can be learned from it.
    private func run(for heard: HeardAudio, track: TrackInfo, fromTake: Bool, open: Bool) -> Run? {
        guard let capture = heard.capture else { return nil }
        let key = ObjectIdentifier(capture)
        if let existing = runs[key] { return existing }
        guard canLearn, !unreadable.contains(track.storageID), LearnedMelody.frameCount(duration: track.duration) > 0
        else { return nil }
        cancelIdleRelease()
        let run = Run(capture: capture, clock: heard.clock, track: track, fromTake: fromTake, open: open)
        runs[key] = run
        return run
    }

    private func submit(_ excerpts: [Excerpt], to run: Run) {
        let fresh = excerpts.filter { excerpt in !run.submitted.contains(excerpt.audio) }
        guard !fresh.isEmpty else { return }
        cancelIdleRelease()
        for excerpt in fresh {
            run.submitted.append(excerpt.audio)
            run.pending += 1
            jobs.append(Job(run: run, excerpt: excerpt, alignment: run.alignment))
        }
        waves[run.track.storageID, default: Wave()].total += fresh.count
        updateProgress()
        pump()
    }

    /// Lets go of a run that is over and has nothing left to process, and with it the run's capture.
    private func finishIfDone(_ run: Run) {
        guard !run.open, run.pending == 0 else { return }
        runs.removeValue(forKey: ObjectIdentifier(run.capture))
        scheduleIdleRelease()
    }

    private func pump() {
        guard !pumping, !jobs.isEmpty else { return }
        pumping = true
        Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        while !jobs.isEmpty {
            let job = jobs.removeFirst()
            current = job
            await process(job)
            current = nil
            job.run.pending -= 1
            waves[job.run.track.storageID, default: Wave()].done += 1
            updateProgress()
            finishIfDone(job.run)
        }
        pumping = false
        waves = [:]
        progressBySong = [:]
        scheduleIdleRelease()
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func process(_ job: Job) async {
        let track = job.run.track
        // Another run may have learned these stretches while the job waited.
        if let known = cache[track.storageID], SongSpans.subtract(job.excerpt.keep, known.learned).isEmpty { return }
        let outcome = await worker.process(
            excerpt: job.excerpt, capture: job.run.capture, clock: job.run.clock, alignment: job.alignment)
        let result: LearningWorker.Output
        switch outcome {
        case .learned(let output): result = output
        case .skipped: return
        case .failed(let code):
            worker.log(.error, "learning an excerpt failed: code \(code)")
            return
        }

        var melody = cache[track.storageID] ?? LearnedMelody(duration: track.duration)
        let added = melody.merge(result.frames, firstFrame: result.firstStoredFrame, keep: job.excerpt.keep)
        guard !added.isEmpty else { return }
        cache[track.storageID] = melody
        save(melody, track: track)
        let seconds = SongSpans.length(added)
        worker.log(
            .default,
            String(
                format: "learned %.1f s of song in %.1f s (separation %.1f s, melody %.1f s)", seconds,
                result.separation + result.melody, result.separation, result.melody))
        onLearned?(track, melody, added)
    }

    private func save(_ melody: LearnedMelody, track: TrackInfo) {
        let store = store
        saveQueue.async {
            do {
                try store.saveMelody(melody, track: track)
            } catch {
                store.note(.error, "a learned melody couldn't be saved: \(lyricsLogText(for: error))")
            }
        }
    }

    /// Every song with excerpts waiting or running has its own progress, so one song's queue never reads as another's.
    private func updateProgress() {
        var waiting: [String: [Job]] = [:]
        for job in [current].compactMap({ $0 }) + jobs { waiting[job.run.track.storageID, default: []].append(job) }
        var next: [String: LearningProgress] = [:]
        for (storageID, jobs) in waiting {
            let wave = waves[storageID] ?? Wave()
            next[storageID] = LearningProgress(
                storageID: storageID, fraction: wave.total > 0 ? Double(wave.done) / Double(wave.total) : 0,
                fromTake: jobs[0].run.fromTake, pending: SongSpans.union(jobs.flatMap(\.excerpt.keep)))
        }
        // A song with nothing waiting starts its next wave from zero.
        waves = waves.filter { waiting[$0.key] != nil }
        progressBySong = next
    }

    // MARK: Memory

    /// Once nothing is waiting and no run is still handing in audio, the vocal model, which holds most of the memory
    /// the app uses while learning, is let go after a short idle. A run that starts in the meantime cancels it.
    private func scheduleIdleRelease() {
        guard jobs.isEmpty, current == nil, runs.isEmpty else { return }
        idleRelease?.cancel()
        let delay = releaseDelay
        let sleep = idleSleep
        idleRelease = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled else { return }
            self?.releaseSeparator()
        }
    }

    private func releaseSeparator() {
        idleRelease = nil
        worker.releaseSeparator()
    }

    private func cancelIdleRelease() {
        idleRelease?.cancel()
        idleRelease = nil
    }

    /// The vocal model is waiting to be let go: nothing is running, and the idle wait hasn't ended.
    var idleReleasePending: Bool { idleRelease != nil }

    /// Returns once no excerpt is waiting or running.
    func waitUntilIdle() async {
        guard pendingJobs > 0 else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Whether anything is waiting, running, or still being handed in.
    var isBusy: Bool { pumping || !jobs.isEmpty || !runs.isEmpty }

    /// How many excerpts are waiting or running.
    var pendingJobs: Int { jobs.count + (current == nil ? 0 : 1) }

    /// Returns once every melody handed to the save queue has been written.
    func waitForSaves() {
        saveQueue.sync {}
    }

    /// A song's melody as the learner holds it, without reading the disk.
    func cachedMelody(for track: TrackInfo) -> LearnedMelody? { cache[track.storageID] }
}

/// The queue that owns the vocal model and the pitch model. Everything that touches either runs on `queue`.
final class LearningWorker: @unchecked Sendable {
    struct Output: Sendable {
        var frames: [MelodyFrame?]
        var firstStoredFrame: Int
        var separation: Double
        var melody: Double
    }

    enum Outcome: Sendable {
        case learned(Output)
        /// The capture had no usable audio for the excerpt.
        case skipped
        case failed(Int)
    }

    private let queue = DispatchQueue(label: "highnote.learning", qos: .utility)
    private let takeRunning = Mutex(false)
    private let holdSteps = Mutex(0)
    private let stub: (@Sendable (ExcerptAudio, () -> Bool) throws -> [MelodyFrame?])?
    private let releaseStub: (@Sendable () -> Void)?
    let log: @Sendable (OSLogType, String) -> Void

    // Touched only on `queue`.
    private var separator: VocalModel?
    private var pitch: RMVPEModel?
    private var extractor: MelodyExtractor?

    init(
        extract: (@Sendable (ExcerptAudio, () -> Bool) throws -> [MelodyFrame?])?, release: (@Sendable () -> Void)?,
        log: @escaping @Sendable (OSLogType, String) -> Void
    ) {
        stub = extract
        releaseStub = release
        self.log = log
    }

    func setYielding(_ value: Bool) {
        takeRunning.withLock { $0 = value }
    }

    var isYielding: Bool {
        takeRunning.withLock { $0 }
    }

    /// Sleeps in 100 ms steps while a take has the machine. It never fails.
    private func holdWhileYielding() {
        while takeRunning.withLock({ $0 }) {
            holdSteps.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// How many 100 ms steps the worker has waited for a take, so a test can tell it is held.
    var heldSteps: Int { holdSteps.withLock { $0 } }

    /// Loads whatever isn't loaded. Returns an error code when it can't.
    func load() async -> Int? {
        await withCheckedContinuation { continuation in
            queue.async {
                do {
                    _ = try self.loadedExtractor()
                    continuation.resume(returning: nil)
                } catch {
                    self.log(.error, "the vocal model couldn't be loaded: \(lyricsLogText(for: error))")
                    continuation.resume(returning: (error as NSError).code)
                }
            }
        }
    }

    /// The models, loaded or reloaded when they aren't. Runs on `queue`.
    private func loadedExtractor() throws -> MelodyExtractor {
        dispatchPrecondition(condition: .onQueue(queue))
        if pitch == nil { pitch = try RMVPEModel() }
        if let separator {
            try separator.reload()
        } else {
            separator = try VocalModel()
        }
        guard let separator, let pitch else { throw VocalModelError.released }
        if let extractor { return extractor }
        let made = MelodyExtractor(separator: separator, pitch: pitch)
        extractor = made
        return made
    }

    /// Lets go of the vocal model. It loads again when the next excerpt needs it.
    func releaseSeparator() {
        queue.async {
            if let releaseStub = self.releaseStub {
                releaseStub()
            } else {
                self.extractor?.releaseSeparator()
            }
        }
    }

    /// Cuts the excerpt out of the capture and reads its melody, on the worker queue.
    func process(excerpt: Excerpt, capture: TapCapture, clock: SongClock, alignment: Double) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.run(excerpt, capture: capture, clock: clock, alignment: alignment))
            }
        }
    }

    private func run(_ excerpt: Excerpt, capture: TapCapture, clock: SongClock, alignment: Double) -> Outcome {
        dispatchPrecondition(condition: .onQueue(queue))
        holdWhileYielding()
        guard let cut = ExcerptPlan.captureFrames(for: excerpt, capture: capture, clock: clock, alignment: alignment)
        else { return .skipped }
        let stereo = capture.stereo(frames: cut.frames)
        let shouldContinue = { [self] () -> Bool in
            holdWhileYielding()
            return true
        }
        do {
            if let stub {
                let audio = ExcerptAudio(
                    left: stereo.left, right: stereo.right, rate: capture.sampleRate, startSong: cut.startSong)
                let frames = try stub(audio, shouldContinue)
                return .learned(Output(frames: frames, firstStoredFrame: cut.firstStoredFrame, separation: 0, melody: 0))
            }
            let extractor = try loadedExtractor()
            let before = extractor.timing
            let frames = try extractor.frames(
                left: stereo.left, right: stereo.right, rate: capture.sampleRate, shouldContinue: shouldContinue)
            return .learned(
                Output(
                    frames: frames, firstStoredFrame: cut.firstStoredFrame,
                    separation: extractor.timing.separation - before.separation,
                    melody: extractor.timing.melody - before.melody))
        } catch {
            return .failed((error as NSError).code)
        }
    }
}
