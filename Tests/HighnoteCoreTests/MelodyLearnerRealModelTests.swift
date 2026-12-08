import Darwin
import Foundation
import Testing

@testable import HighnoteCore

/// Runs the learner with the real models over synthetic audio and watches the process's memory footprint. It is
/// opt-in, because it loads a 405 MB model and takes a minute: `HIGHNOTE_REAL_MODEL=1 swift test --filter
/// MelodyLearnerRealModelTests`. Nothing is played and no microphone is opened.
@MainActor
@Suite(
    .enabled(
        if: ProcessInfo.processInfo.environment["HIGHNOTE_REAL_MODEL"] == "1"
            && FileManager.default.fileExists(atPath: VocalModelPin.installedURL.path)
            && FileManager.default.fileExists(atPath: RMVPEModel.installedURL.path)))
struct MelodyLearnerRealModelTests {
    /// The process's memory footprint in MB, the number Activity Monitor shows as Memory.
    private static func footprintMB() -> Int {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? Int(info.ri_phys_footprint / 1_000_000) : -1
    }

    @Test func theFootprintFallsBackOnceTheLearnerIsIdle() async throws {
        let rate = 48_000.0
        let seconds = 75.0
        // A harmonic voice over a steady instrument, as a stereo mix.
        let voice = harmonicTone(
            frequency: { 440 * pow(2, (testMelody($0) - 69) / 12) }, seconds: seconds, rate: rate,
            harmonics: reciprocalHarmonics(6))
        let capture = try #require(TapCapture(sampleRate: rate))
        capture.arm(fromHost: 0)
        var interleaved = [Float](repeating: 0, count: 8_192)
        var frame = 0
        while frame < voice.count {
            let count = min(4_096, voice.count - frame)
            for i in 0..<count {
                interleaved[2 * i] = voice[frame + i] * 0.1
                interleaved[2 * i + 1] = voice[frame + i] * 0.1
            }
            interleaved.withUnsafeBufferPointer {
                capture.appendStereo($0, frames: count, hostTime: Double(frame) / rate, restarted: false)
            }
            frame += count
        }

        let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-real-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let learner = MelodyLearner(
            store: SongHistoryStore(directory: directory, log: { _, _ in }),
            downloader: ModelDownloader(directory: directory), releaseDelay: 2)
        #expect(learner.canLearn)
        let track = TrackInfo(title: "Synthetic", artist: "Test", album: "", duration: seconds, persistentID: "5245414C4D4F44454C")
        let before = Self.footprintMB()

        learner.prepare()
        let heard = HeardAudio(
            capture: capture, clock: SongClock(anchorTapHost: 0, anchorSong: 0), usable: SongSpan(0, seconds))
        learner.learn(heard, toLearn: [SongSpan(0, seconds)], track: track, alignment: 0, fromTake: false)
        var peak = before
        let started = Date()
        while learner.isBusy {
            peak = max(peak, Self.footprintMB())
            try #require(Date().timeIntervalSince(started) < 300, "the learner never finished")
            try await Task.sleep(for: .milliseconds(100))
        }
        let work = Date().timeIntervalSince(started)
        let done = Self.footprintMB()

        // The learner releases the vocal model after a short idle, and the footprint comes down some seconds later.
        let idle = Date()
        var after = done
        var fell: Double?
        while Date().timeIntervalSince(idle) < 10 {
            try await Task.sleep(for: .milliseconds(250))
            after = Self.footprintMB()
            if fell == nil, after < done - 100 { fell = Date().timeIntervalSince(idle) }
        }
        print(
            "footprint: before \(before) MB, peak \(peak) MB over \(Int(work)) s, at the end \(done) MB, "
                + "\(after) MB after 10 s idle, first dropped by 100 MB after \(fell.map { String(format: "%.1f s", $0) } ?? "never")")

        let melody = try #require(learner.cachedMelody(for: track))
        #expect(melody.learned == [SongSpan(0, seconds)])
        #expect(after < 1_000, "\(after) MB 10 s after the learner went idle")
        #expect(fell != nil, "releasing the vocal model never gave memory back")
    }
}
