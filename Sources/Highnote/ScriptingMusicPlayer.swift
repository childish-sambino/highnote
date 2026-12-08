import AppKit
import CoreServices
import Foundation
import HighnoteCore
import ScriptingBridge

// The parts of Music's scripting dictionary that Highnote uses, as Scripting Bridge reads them.

@objc enum MusicStateCode: AEKeyword {
    case stopped = 0x6B50_5353  // 'kPSS'
    case playing = 0x6B50_5350  // 'kPSP'
    case paused = 0x6B50_5370  // 'kPSp'
    case fastForwarding = 0x6B50_5346  // 'kPSF'
    case rewinding = 0x6B50_5352  // 'kPSR'
}

@objc protocol MusicScripting {
    @objc optional var playerState: MusicStateCode { get }
    @objc optional var playerPosition: Double { get }
    @objc optional func setPlayerPosition(_ value: Double)
    @objc optional var currentTrack: MusicTrackScripting { get }
    @objc optional func pause()
    @objc optional func playOnce(_ once: Bool)
}

@objc protocol MusicTrackScripting {
    @objc optional var name: String { get }
    @objc optional var artist: String { get }
    @objc optional var album: String { get }
    @objc optional var duration: Double { get }
    @objc optional var persistentID: String { get }
}

extension SBApplication: MusicScripting {}
extension SBObject: MusicTrackScripting {}

/// Records the error number of an Apple Event that failed. Without a delegate, Scripting Bridge raises an
/// Objective-C exception that Swift can't catch.
final class EventErrors: NSObject, SBApplicationDelegate {
    var number: Int?

    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: any Error) -> Any? {
        let nsError = error as NSError
        number = nsError.userInfo["ErrorNumber"] as? Int ?? nsError.code
        return nil
    }
}

/// Owns the Scripting Bridge application and sends every Apple Event from one serial queue, so a busy Music
/// stalls that queue and not the main thread. Bridge objects never leave the queue.
final class MusicBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "highnote.music", qos: .userInitiated)
    private let errors = EventErrors()
    private var application: SBApplication?

    static func error(for number: Int) -> MusicPlayerError {
        switch number {
        case -1743: .notAllowed
        case -600, -609: .notRunning
        default: .failed(number)
        }
    }

    /// Runs `body` on the queue with Music's application object. An Apple Event that failed during the body and
    /// wasn't cleared by it becomes the thrown error.
    func run<T: Sendable>(_ body: @escaping @Sendable (any MusicScripting, EventErrors) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                // Checked here too, since Music may have quit after the main actor looked, and an event sent to a
                // quit Music would launch it.
                guard let app = self.musicApplication(), app.isRunning else {
                    continuation.resume(throwing: MusicPlayerError.notRunning)
                    return
                }
                self.errors.number = nil
                do {
                    let value = try body(app, self.errors)
                    if let number = self.errors.number { throw Self.error(for: number) }
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Whether Highnote may send Music Apple Events. With `ask`, a first request shows the system prompt, and
    /// the call waits on the queue until it's answered.
    func permission(ask: Bool) async -> OSStatus {
        await withCheckedContinuation { continuation in
            queue.async {
                let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music")
                let status = AEDeterminePermissionToAutomateTarget(
                    target.aeDesc, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
                continuation.resume(returning: status)
            }
        }
    }

    /// Made on first use, with the delegate and a 3 s timeout in place before any event goes out.
    private func musicApplication() -> SBApplication? {
        if let application { return application }
        guard let app = SBApplication(bundleIdentifier: "com.apple.Music") else { return nil }
        app.delegate = errors
        app.timeout = 180
        application = app
        return app
    }
}

/// Controls Music through Apple Events. It sends nothing while Music isn't running, so it never launches it.
@MainActor
final class ScriptingMusicPlayer: MusicPlayer {
    private let bridge = MusicBridge()

    private var musicIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }

    private func requireRunning() throws {
        guard musicIsRunning else { throw MusicPlayerError.notRunning }
    }

    func access() async -> MusicAccess {
        guard musicIsRunning else { return .musicNotRunning }
        switch await bridge.permission(ask: false) {
        case noErr: return .allowed
        case -1744: return .notAsked
        case -600: return .musicNotRunning
        default: return .denied
        }
    }

    func requestAccess() async throws {
        try requireRunning()
        switch await bridge.permission(ask: true) {
        case noErr: return
        case -1743: throw MusicPlayerError.notAllowed
        case -600: throw MusicPlayerError.notRunning
        case let status: throw MusicPlayerError.failed(Int(status))
        }
    }

    func status() async throws -> PlayerStatus {
        try requireRunning()
        return try await bridge.run { app, errors in
            let code = app.playerState
            if let number = errors.number { throw MusicBridge.error(for: number) }
            let state: PlayerState =
                switch code {
                case .stopped?: .stopped
                case .playing?: .playing
                case .paused?: .paused
                default: .other
                }

            let before = HostClock.now()
            var position = app.playerPosition
            let after = HostClock.now()
            var positionHostTime: Double? = (before + after) / 2
            var roundTrip: Double? = after - before
            if errors.number != nil {
                position = nil
                positionHostTime = nil
                roundTrip = nil
                errors.number = nil
            }

            var track: TrackInfo?
            if let current = app.currentTrack {
                let title = current.name
                let artist = current.artist
                let album = current.album
                let duration = current.duration
                let persistentID = current.persistentID
                if errors.number == nil, let title, let artist, let album, let duration {
                    track = TrackInfo(
                        title: title, artist: artist, album: album, duration: duration,
                        persistentID: persistentID?.isEmpty == false ? persistentID : nil)
                }
            }
            errors.number = nil

            return PlayerStatus(
                state: state, position: position, positionHostTime: positionHostTime, positionRoundTrip: roundTrip,
                track: track)
        }
    }

    func play() async throws {
        try requireRunning()
        try await bridge.run { app, _ -> Void in
            app.playOnce?(false)
        }
    }

    func pause() async throws {
        try requireRunning()
        try await bridge.run { app, _ -> Void in
            app.pause?()
        }
    }

    func seek(to seconds: Double) async throws {
        try requireRunning()
        try await bridge.run { app, _ -> Void in
            app.setPlayerPosition?(seconds)
        }
    }
}
