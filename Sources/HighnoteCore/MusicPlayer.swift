import CryptoKit
import Foundation

public enum PlayerState: Sendable, Equatable {
    case stopped, playing, paused, other
}

public struct TrackInfo: Codable, Sendable, Equatable {
    public var title: String
    public var artist: String
    public var album: String
    /// Seconds.
    public var duration: Double
    public var persistentID: String?

    public init(title: String, artist: String, album: String, duration: Double, persistentID: String?) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.persistentID = persistentID
    }

    /// The song's key on disk: Music's persistent ID, or, for a track without one, a hash of its title, artist,
    /// and whole-second duration.
    public var storageID: String {
        if let persistentID, !persistentID.isEmpty { return persistentID }
        let wholeSeconds = duration.isFinite ? Int(min(max(duration, 0), 1e9).rounded()) : 0
        let digest = SHA256.hash(data: Data("\(title)\n\(artist)\n\(wholeSeconds)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// `storageID` as the name of a folder, or nil when it holds a path separator or is `.` or `..`, which would
    /// put a song's files outside the folder they belong in.
    public var storageFolderName: String? {
        let id = storageID
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\0") else { return nil }
        return id
    }
}

public struct PlayerStatus: Sendable, Equatable {
    public var state: PlayerState
    /// Seconds into the current track.
    public var position: Double?
    /// The host time at the midpoint of the request that read the position.
    public var positionHostTime: Double?
    /// How long the request that read the position took, in seconds.
    public var positionRoundTrip: Double?
    public var track: TrackInfo?

    public init(
        state: PlayerState, position: Double? = nil, positionHostTime: Double? = nil,
        positionRoundTrip: Double? = nil, track: TrackInfo? = nil
    ) {
        self.state = state
        self.position = position
        self.positionHostTime = positionHostTime
        self.positionRoundTrip = positionRoundTrip
        self.track = track
    }
}

public enum MusicAccess: Sendable, Equatable {
    case allowed, notAsked, denied, musicNotRunning
}

public enum MusicPlayerError: Error, Equatable {
    case notRunning
    case notAllowed
    case failed(Int)
}

/// Music's transport, driven through Apple Events.
@MainActor
public protocol MusicPlayer: AnyObject {
    /// Whether Highnote may control Music, without asking.
    func access() async -> MusicAccess
    /// Asks the user for permission when it hasn't been asked yet, and returns once it is allowed.
    func requestAccess() async throws
    func status() async throws -> PlayerStatus
    func play() async throws
    func pause() async throws
    func seek(to seconds: Double) async throws
}
