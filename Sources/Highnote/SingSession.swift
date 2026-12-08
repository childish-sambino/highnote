import AppKit
import CoreAudio
import Foundation
import HighnoteCore
import Observation
import os

@MainActor
@Observable
final class SingSession {
    enum ModelStatus: Equatable {
        case missing
        case loading
        case ready
        case failed(String)

        /// What the log and the trace say: the state only, since a failure's text can hold a path.
        var logText: String {
            switch self {
            case .missing: "Model missing"
            case .loading: "Model loading"
            case .ready: "Model ready"
            case .failed: "Model failed"
            }
        }

        var text: String {
            switch self {
            case .missing: "Model missing. Run tmp/model-venv/bin/python -I scripts/convert_rmvpe.py"
            case .loading: "Model loading"
            case .ready: "Model ready"
            case .failed(let message): "Model failed: \(message)"
            }
        }
    }

    let history = PitchHistory()
    @ObservationIgnored private(set) lazy var mic = MicInput(history: history)

    private(set) var micStatus = "Microphone starting"
    private(set) var musicStatus = "Music isn't running"
    private(set) var inputLatency = 0.0
    private(set) var modelStatus = ModelStatus.missing
    private(set) var outputDeviceName = ""
    private(set) var reportedOutputLatency = 0.0
    /// The song is playing through speakers, so the mic hears it and the singer's line can't be trusted.
    private(set) var outputPlaysIntoTheRoom = false
    private(set) var targetStats = TargetTracker.Stats()
    private(set) var targetTrailMilliseconds: Double?
    private(set) var targetError: String?
    /// The tap is open, with the mic too during a take.
    private(set) var listening = false
    /// Learns each song's melody from the audio of silent listens and takes.
    @ObservationIgnored private(set) lazy var learner = MelodyLearner(
        store: SongHistoryStore(), downloader: ModelDownloader(directory: VocalModelPin.directory))
    @ObservationIgnored private(set) lazy var takes = TakeController(
        player: ScriptingMusicPlayer(), audio: self,
        lyrics: LyricsClient(cacheDirectory: LyricsClient.defaultCacheDirectory), store: SongHistoryStore(),
        learner: learner)

    /// Extra delay for the output device, in milliseconds, saved per device. It covers whatever the device
    /// doesn't report, such as a Bluetooth headset's buffering.
    var outputAdjustMilliseconds = 0.0 {
        didSet {
            guard let outputUID else { return }
            UserDefaults.standard.set(outputAdjustMilliseconds, forKey: "outputAdjustMilliseconds.\(outputUID)")
        }
    }

    var outputLatency: Double { reportedOutputLatency + outputAdjustMilliseconds / 1000 }

    var showsSilenceWarning: Bool { targetStats.tapLooksSilent && musicStatus == "Music is playing" }

    @ObservationIgnored private var started = false
    /// Launched with `-listenAtLaunch YES`: the mic runs with no takes and no control of Music.
    @ObservationIgnored private(set) var listensAtLaunch = false
    @ObservationIgnored private var outputUID: String?
    @ObservationIgnored private var outputObserver: DefaultOutputObserver?
    @ObservationIgnored private var tracker: TargetTracker?
    @ObservationIgnored private var trace: SessionTrace?

    func start() {
        guard !started else { return }
        started = true
        refreshOutputDevice()
        outputObserver = DefaultOutputObserver(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.outputDeviceChanged() }
        }

        // `bool(forKey:)` also reads a launch argument such as `-sessionTraces NO`, which arrives as a string.
        if UserDefaults.standard.object(forKey: "sessionTraces") == nil || UserDefaults.standard.bool(forKey: "sessionTraces") {
            trace = SessionTrace(directory: SessionTrace.defaultDirectory, origin: HostClock.now())
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.recordLastSecond()
                    self?.trace?.close()
                }
            }
        }

        takes.onEvent = { [weak self] event in
            MainActor.assumeIsolated { self?.recordTakeEvent(event) }
        }

        // `bool(forKey:)` also reads a launch argument such as `-listenAtLaunch YES`.
        listensAtLaunch = UserDefaults.standard.bool(forKey: "listenAtLaunch")
        if listensAtLaunch {
            Task { await listenWithoutMusicControl() }
        }
        Task { await loadModel() }
        Task {
            var iteration = 0
            while !Task.isCancelled {
                pollMusic()
                refreshMic()
                if let device = AudioDevices.defaultOutputDevice() {
                    outputPlaysIntoTheRoom = AudioDevices.playsIntoTheRoom(device)
                }
                if listening {
                    recordLastSecond()
                } else if NSApp.isActive, iteration.isMultiple(of: 2) {
                    await takes.refreshIdle()
                }
                iteration += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func startTake() {
        run { await $0.startFullRun(from: UserDefaults.standard.double(forKey: "takeStartSeconds")) }
    }

    /// Plays one part of the song again, with a run-up.
    func retry(section: Int) {
        run { await $0.retry(section: section) }
    }

    /// Plays the parts of the song that aren't learned yet, with Music muted.
    func finishLearning() {
        run { await $0.finishLearning() }
    }

    /// Ends the silent listen and starts a take instead.
    func singNowInstead() {
        takes.singNowInstead()
    }

    /// Starts a run with `start`, then ticks it every 100 ms until it ends. A run that ends by reaching its own end
    /// can leave another queued, which starts once Music is paused.
    private func run(_ start: @escaping @MainActor (TakeController) async -> Void) {
        guard takes.phase == .idle, !listensAtLaunch else { return }
        Task {
            await start(takes)
            repeat {
                while takes.phase == .running {
                    await takes.tick()
                    try? await Task.sleep(for: .milliseconds(100))
                }
                await takes.startNextQueuedRun()
            } while takes.phase == .running
        }
    }

    func stopTake() {
        takes.requestStop()
    }

    /// Opens the mic, and the tap when it can, without touching Music. It runs until the app quits.
    private func listenWithoutMusicControl() async {
        await mic.start()
        refreshMic()
        listening = true
        startTapWithoutMusicControl()
    }

    private func startTapWithoutMusicControl() {
        guard listensAtLaunch, listening, modelStatus == .ready, let tracker else { return }
        let processes = ProcessTap.processObjects(bundleID: "com.apple.Music")
        guard !processes.isEmpty else { return }
        do {
            try tracker.start(processes: processes)
            targetError = nil
        } catch {
            targetError = "Can't tap Music: \(error)"
        }
    }

    private func recordTakeEvent(_ event: TakeEvent) {
        switch event {
        case .anchored(let tapHost, let song, let duration):
            trace?.appendEvent("clock", hostTime: tapHost, fields: ["song": Self.rounded(song), "duration": duration])
        case .position(let hostTime, let roundTrip, let song):
            trace?.appendEvent(
                "position", hostTime: hostTime, fields: ["rtt": Self.rounded(roundTrip), "song": Self.rounded(song)])
        case .aligned(let tapHost, let lag, let frames, let cents):
            trace?.appendEvent(
                "aligned", hostTime: tapHost,
                fields: [
                    "lag": lag.map { Self.rounded($0) as Any } ?? NSNull(), "frames": frames,
                    "cents": cents.map { Self.rounded($0) as Any } ?? NSNull(),
                ])
        case .ended(let tapHost, let song, let pausedPosition, let leadingZeroSeconds):
            trace?.appendEvent(
                "takeEnd", hostTime: tapHost,
                fields: [
                    "song": Self.rounded(song),
                    "paused": pausedPosition.map { Self.rounded($0) as Any } ?? NSNull(),
                    "leadingZeros": leadingZeroSeconds.map { Self.rounded($0) as Any } ?? NSNull(),
                ])
            recordLastSecond()
        }
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 1e5).rounded() / 1e5
    }

    private func loadModel() async {
        guard FileManager.default.fileExists(atPath: RMVPEModel.installedURL.path) else {
            modelStatus = .missing
            return
        }
        let threshold = UserDefaults.standard.object(forKey: "voicingThreshold") as? Double
            ?? TargetTracker.defaultVoicingThreshold
        let tracker = TargetTracker(history: history, voicingThreshold: threshold)
        modelStatus = .loading
        do {
            try await tracker.loadModel(url: RMVPEModel.installedURL)
            self.tracker = tracker
            modelStatus = .ready
            pollMusic()
            startTapWithoutMusicControl()
        } catch {
            modelStatus = .failed("\(error)")
        }
    }

    private func refreshOutputDevice() {
        guard let device = AudioDevices.defaultOutputDevice() else { return }
        outputDeviceName = AudioDevices.name(device) ?? "Output"
        reportedOutputLatency = AudioDevices.reportedOutputLatency(device)
        outputPlaysIntoTheRoom = AudioDevices.playsIntoTheRoom(device)
        outputUID = AudioDevices.uid(device)
        if let outputUID {
            let saved = UserDefaults.standard.object(forKey: "outputAdjustMilliseconds.\(outputUID)") as? Double
            outputAdjustMilliseconds = saved ?? 0
        }
    }

    /// The tap's aggregate device is built on the default output, so a take that is under way can't go on.
    private func outputDeviceChanged() {
        refreshOutputDevice()
        if listening, takes.phase != .idle { takes.requestStop(because: .outputChanged) }
    }

    /// What the log and the trace say about the mic. Its name and a failure's text stay out: a name such as
    /// "Someone's AirPods" carries the account's name.
    private var micLogText: String {
        switch mic.state {
        case .off: "Microphone off"
        case .running: "Microphone running"
        case .denied: "Microphone access denied"
        case .failed: "Microphone failed"
        }
    }

    private func refreshMic() {
        inputLatency = mic.inputLatency
        switch mic.state {
        case .off: micStatus = "Microphone off"
        case .running(let name): micStatus = "Microphone: \(name)"
        case .denied: micStatus = "Microphone access denied. Allow it under System Settings > Privacy & Security > Microphone."
        case .failed(let message): micStatus = "Microphone failed: \(message)"
        }
    }

    /// The last second's readings go to the session trace, and one summary line goes to the system log:
    /// `log show --last 10m --predicate 'subsystem == "io.github.childish-sambino.highnote"'`
    private func recordLastSecond() {
        let now = HostClock.now()
        let d = mic.takeDiagnostics()
        if let trace {
            let status = SessionTrace.Status(
                music: musicStatus, microphone: micLogText, output: SessionTrace.outputLabel(forUID: outputUID), inputLatency: inputLatency,
                outputLatency: outputLatency, diagnostics: d)
            trace.append(history.snapshot(since: trace.since), status: status, now: now)
        }

        let snapshot = history.snapshot(since: now - 1)
        let singer = Self.summary(snapshot.singer)
        let target = Self.summary(snapshot.target)
        let trail = targetTrailMilliseconds.map { String(format: "%.0f ms", $0) } ?? "none"
        let detector = String(
            format: "%d windows: %d quiet, %d unclear (mean clarity %.2f), %d voiced, %d octave jumps, level %.0f to %.0f dB",
            d.windows, d.tooQuiet, d.unclear, d.unclear > 0 ? d.unclearClaritySum / Double(d.unclear) : 0.0, d.voiced,
            d.octaveJumps, d.floorRMS > 0 && d.floorRMS.isFinite ? 20 * log10(Double(d.floorRMS)) : -120.0,
            d.peakRMS > 0 ? 20 * log10(Double(d.peakRMS)) : -120.0)
        Self.logger.notice(
            "singer \(singer, privacy: .public) | detector \(detector, privacy: .public) | target \(target, privacy: .public), trail \(trail, privacy: .public) | \(self.micLogText, privacy: .public) | \(self.musicStatus, privacy: .public) | \(self.modelStatus.logText, privacy: .public)"
        )
    }

    /// Points, how many carry a pitch, and the median and range of those pitches as MIDI notes.
    private static func summary(_ points: [PitchPoint]) -> String {
        let notes = points.compactMap(\.midi).sorted()
        guard let low = notes.first, let high = notes.last else { return "\(points.count) points, 0 voiced" }
        return String(
            format: "%d points, %d voiced, median %.1f, range %.1f to %.1f", points.count, notes.count,
            notes[notes.count / 2], low, high)
    }

    private static let logger = Logger(subsystem: "io.github.childish-sambino.highnote", category: "session")

    private func pollMusic() {
        let processes = ProcessTap.processObjects(bundleID: "com.apple.Music")
        if processes.isEmpty {
            musicStatus = "Music isn't running"
        } else {
            musicStatus = ProcessTap.isPlaying(processes) ? "Music is playing" : "Music is paused"
        }

        guard listening, let tracker else { return }
        targetStats = tracker.stats
        if let newest = targetStats.newestTargetTime, targetStats.tapping {
            targetTrailMilliseconds = (HostClock.now() - (newest + outputLatency)) * 1000
        } else {
            targetTrailMilliseconds = nil
        }
    }
}

extension SingSession: TakeAudio {
    func startListening(capture: Bool) async throws {
        guard modelStatus == .ready, let tracker else { throw TakeProblem.modelNotReady(modelStatus.text) }
        history.clear()
        await mic.start()
        refreshMic()
        guard case .running = mic.state else {
            // The mic is already off, and its state says why: access denied, no input device, or a failed start.
            throw TakeProblem.micUnavailable(micStatus)
        }
        do {
            try openTap(tracker, muted: false, capture: capture)
        } catch {
            mic.stop()
            refreshMic()
            throw error
        }
        listening = true
    }

    /// Opens the tap on Music with Music's own output muted. The mic stays closed.
    func startSilentListening(capture: Bool) async throws {
        guard modelStatus == .ready, let tracker else { throw TakeProblem.modelNotReady(modelStatus.text) }
        history.clear()
        try openTap(tracker, muted: true, capture: capture)
        listening = true
    }

    private func openTap(_ tracker: TargetTracker, muted: Bool, capture: Bool) throws {
        let processes = ProcessTap.processObjects(bundleID: "com.apple.Music")
        guard !processes.isEmpty else { throw TakeProblem.noMusicAudio }
        do {
            try tracker.start(processes: processes, muted: muted, capture: capture)
        } catch {
            targetError = "Can't tap Music: \(error)"
            throw TakeProblem.noMusicAudio
        }
        targetError = nil
    }

    var captureTimes: CaptureTimes? {
        tracker?.capture?.times
    }

    func armCapture(fromHost host: Double) {
        tracker?.capture?.arm(fromHost: host)
    }

    var liveCapture: TapCapture? {
        tracker?.capture
    }

    func takeCapture() -> TapCapture? {
        tracker?.takeCapture()
    }

    func stopListening() {
        tracker?.stop()
        // A mic that never started keeps its state, so the status bar still says why.
        if case .running = mic.state { mic.stop() }
        refreshMic()
        listening = false
        targetStats = TargetTracker.Stats()
        targetTrailMilliseconds = nil
    }

    func snapshot(since: Double) -> PitchSnapshot {
        history.snapshot(since: since)
    }

    var tapTimes: TapTimes? {
        guard let stats = tracker?.stats, let start = stats.segmentStartHostTime, let newest = stats.newestTapHostTime
        else { return nil }
        return TapTimes(segmentStart: start, newest: newest, leadingZeroSeconds: stats.leadingZeroSeconds)
    }

    var tapLooksSilent: Bool {
        tracker?.stats.tapLooksSilent ?? false
    }

    var musicIsOutputting: Bool {
        ProcessTap.isPlaying(ProcessTap.processObjects(bundleID: "com.apple.Music"))
    }
}
