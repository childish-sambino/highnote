import AVFoundation
import CoreAudio
import Foundation
import HighnoteCore
import Synchronization

/// The singer's microphone, read with an IO proc on the input device itself. Each IO cycle arrives in the
/// device's own format with the host time it was captured, and goes into a ring that a worker thread turns
/// into pitch.
@MainActor
final class MicInput {
    enum State: Equatable {
        case off
        case running(String)
        case denied
        case failed(String)
    }

    private(set) var state: State = .off
    /// Seconds from the air reaching the mic to the samples' host time, as the input reports it.
    private(set) var inputLatency = 0.0

    private let history: PitchHistory
    private let ioQueue = DispatchQueue(label: "highnote.mic-io", qos: .userInteractive)
    private var device = AudioDeviceID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var worker: MicPitchWorker?
    private var sampleRate = 0.0
    private var rateListener: AudioObjectPropertyListenerBlock?

    init(history: PitchHistory) {
        self.history = history
    }

    func start() async {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                state = .denied
                return
            }
        default:
            state = .denied
            return
        }
        configureAndStart()
    }

    /// What the pitch detector did with the mic since the last call.
    func takeDiagnostics() -> SingerTracker.Diagnostics {
        worker?.takeDiagnostics() ?? SingerTracker.Diagnostics()
    }

    func stop() {
        if device != kAudioObjectUnknown {
            if let rateListener {
                var addr = AudioDevices.address(kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(device, &addr, .main, rateListener)
            }
            if let procID {
                AudioDeviceStop(device, procID)
                AudioDeviceDestroyIOProcID(device, procID)
            }
        }
        rateListener = nil
        procID = nil
        device = AudioDeviceID(kAudioObjectUnknown)
        worker?.cancel()
        worker = nil
        state = .off
    }

    private func configureAndStart() {
        stop()
        // The built-in mic keeps AirPods out of their call-quality mode. Without one, the default input is used.
        guard let device = AudioDevices.builtInInputDevice() ?? AudioDevices.defaultInputDevice() else {
            state = .failed("No microphone found.")
            return
        }
        guard let format = AudioDevices.floatInputFormat(device) else {
            state = .failed("The microphone reports no usable audio format.")
            return
        }

        let ring = SampleRing(capacity: Int(format.mSampleRate * 2), sampleRate: format.mSampleRate)
        let semaphore = DispatchSemaphore(value: 0)
        var procID: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(
            &procID, device, ioQueue, Self.makeIOBlock(ring: ring, semaphore: semaphore))
        guard status == noErr, let procID else {
            state = .failed("\(CoreAudioError(what: "creating the microphone IO proc", status: status))")
            return
        }

        let worker = MicPitchWorker(ring: ring, semaphore: semaphore, history: history)
        worker.start()
        status = AudioDeviceStart(device, procID)
        guard status == noErr else {
            worker.cancel()
            AudioDeviceDestroyIOProcID(device, procID)
            state = .failed("\(CoreAudioError(what: "starting the microphone", status: status))")
            return
        }

        self.device = device
        self.procID = procID
        self.worker = worker
        sampleRate = format.mSampleRate
        inputLatency = AudioDevices.reportedInputLatency(device)
        state = .running(AudioDevices.name(device) ?? "Microphone")

        // The ring and the detector are sized for one rate, so a new rate needs a new start.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.rateMayHaveChanged() }
        }
        var addr = AudioDevices.address(kAudioDevicePropertyNominalSampleRate)
        if AudioObjectAddPropertyListenerBlock(device, &addr, .main, listener) == noErr {
            rateListener = listener
        }
    }

    private func rateMayHaveChanged() {
        guard device != kAudioObjectUnknown,
            let rate = AudioDevices.float64Property(device, kAudioDevicePropertyNominalSampleRate), rate != sampleRate
        else { return }
        configureAndStart()
    }

    /// Built outside the main actor: a closure made inside a `@MainActor` method traps when the IO queue
    /// calls it.
    nonisolated static func makeIOBlock(ring: SampleRing, semaphore: DispatchSemaphore) -> AudioDeviceIOBlock {
        { _, input, inputTime, _, _ in
            ring.writeDownmix(input, hostTime: HostClock.seconds(inputTime))
            semaphore.signal()
        }
    }
}

/// Runs the pitch detector on its own thread, once per hop of new mic audio.
final class MicPitchWorker: @unchecked Sendable {
    private let ring: SampleRing
    private let semaphore: DispatchSemaphore
    private let history: PitchHistory
    private let cancelled = Atomic<Bool>(false)
    private let diagnostics = Mutex(SingerTracker.Diagnostics())
    private var tracker: SingerTracker
    private var readIndex: Int64 = 0

    init(ring: SampleRing, semaphore: DispatchSemaphore, history: PitchHistory) {
        self.ring = ring
        self.semaphore = semaphore
        self.history = history
        tracker = SingerTracker(sampleRate: ring.sampleRate)
    }

    func start() {
        let thread = Thread { [self] in loop() }
        thread.name = "highnote.mic-pitch"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func takeDiagnostics() -> SingerTracker.Diagnostics {
        diagnostics.withLock { current in
            defer { current = SingerTracker.Diagnostics() }
            return current
        }
    }

    func cancel() {
        cancelled.store(true, ordering: .relaxed)
        semaphore.signal()
    }

    private func loop() {
        while true {
            semaphore.wait()
            if cancelled.load(ordering: .relaxed) { return }
            guard let read = ring.read(after: readIndex) else { continue }
            if read.restarted { tracker.reset() }
            history.appendSinger(tracker.process(read.samples, startTime: read.hostTime(ofIndex: read.startIndex)))
            readIndex = read.endIndex
            let taken = tracker.takeDiagnostics()
            diagnostics.withLock { $0.add(taken) }
        }
    }
}
