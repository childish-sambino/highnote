import Foundation
import os

/// What LRCLIB knows about a song.
public enum LyricsLookup: Codable, Sendable, Equatable {
    case found(id: Int, synced: String)
    case instrumental
    case noSyncedLyrics
    case notFound
}

public protocol HTTPTransport: Sendable {
    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// Where a song's synced lyrics come from. Nil means Highnote couldn't find out, as when the network is down.
@MainActor
public protocol LyricsSource: AnyObject {
    func lyrics(for track: TrackInfo) async -> LyricsLookup?
}

/// What an error says in a log line. A `URLError` carries the request URL, which holds the song's title and artist,
/// and a file error carries a path under the user's home folder, so a log line gets the error's code only.
func lyricsLogText(for error: any Error) -> String {
    if let urlError = error as? URLError { return "network error \(urlError.code.rawValue)" }
    return "\(type(of: error)) error \((error as NSError).code)"
}

/// Looks songs up on LRCLIB (https://lrclib.net) and keeps each answer on disk.
@MainActor
public final class LyricsClient: LyricsSource {
    /// Keep in step with the version in `Info.plist`.
    public static let userAgent = "Highnote/0.2.0"
    public nonisolated static let defaultCacheDirectory = URL.applicationSupportDirectory
        .appending(path: "Highnote", directoryHint: .isDirectory)
        .appending(path: "Songs", directoryHint: .isDirectory)

    private static let maxAttempts = 5
    private static let notFoundLifetime: TimeInterval = 7 * 24 * 3600
    private nonisolated static let logger = Logger(subsystem: "io.github.childish-sambino.highnote", category: "lyrics")

    private nonisolated static func writeToSystemLog(_ level: OSLogType, _ text: String) {
        logger.log(level: level, "\(text, privacy: .public)")
    }

    /// The longest the doubling backoff waits, and the longest a server's `Retry-After` can make a lookup wait.
    private static let maxBackoff = 20.0
    private static let maxRetryDelay = 60.0

    private struct CacheEntry: Codable {
        var fetched: Date
        var lookup: LyricsLookup
    }

    private struct Record: Decodable {
        var id: Int
        var instrumental: Bool?
        var syncedLyrics: String?
    }

    private let cacheDirectory: URL?
    private let transport: any HTTPTransport
    private let sleep: @MainActor (Double) async -> Void
    private let jitter: () -> Double
    private let now: () -> Date
    private let log: (OSLogType, String) -> Void

    /// With a nil `cacheDirectory`, every lookup goes to the network. `log` receives each log line, which never
    /// holds a title, an artist, an album, lyrics, or a path. Without one, the lines go to the system log.
    public init(
        cacheDirectory: URL?, transport: any HTTPTransport = URLSessionTransport(),
        sleep: @escaping @MainActor (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        jitter: @escaping () -> Double = { .random(in: 0...0.3) }, now: @escaping () -> Date = Date.init,
        log: ((OSLogType, String) -> Void)? = nil
    ) {
        self.cacheDirectory = cacheDirectory
        self.transport = transport
        self.sleep = sleep
        self.jitter = jitter
        self.now = now
        self.log = log ?? Self.writeToSystemLog
    }

    public func lyrics(for track: TrackInfo) async -> LyricsLookup? {
        if let cached = cached(track) { return cached }
        guard let request = Self.request(for: track) else { return nil }

        var failure = ""
        for attempt in 1...Self.maxAttempts {
            var retryAfter: Double?
            do {
                let (data, response) = try await transport.get(request)
                switch response.statusCode {
                case 200:
                    guard let lookup = Self.lookup(data: data, response: response) else {
                        log(.error, "lyrics lookup got a reply it couldn't read")
                        return nil
                    }
                    return finish(lookup, track: track, attempt: attempt)
                case 400, 404:
                    return finish(.notFound, track: track, attempt: attempt)
                case let status where HTTPRetry.retriedStatuses.contains(status):
                    failure = "HTTP \(status)"
                    retryAfter = HTTPRetry.retryAfter(response)
                default:
                    log(.error, "lyrics lookup got HTTP \(response.statusCode)")
                    return nil
                }
            } catch let error as URLError where HTTPRetry.retriedErrors.contains(error.code) {
                failure = lyricsLogText(for: error)
            } catch {
                log(.error, "lyrics lookup failed: \(lyricsLogText(for: error))")
                return nil
            }

            guard attempt < Self.maxAttempts else { break }
            let delay = HTTPRetry.delay(
                attempt: attempt, retryAfter: retryAfter, maxBackoff: Self.maxBackoff, maxRetryAfter: Self.maxRetryDelay,
                jitter: jitter())
            log(
                .default,
                "lyrics lookup failed (attempt \(attempt) of \(Self.maxAttempts)): \(failure); retrying in \(String(format: "%.1f", delay)) s"
            )
            await sleep(delay)
        }
        log(.error, "lyrics lookup gave up")
        return nil
    }

    /// Caches and reports a definite answer.
    private func finish(_ lookup: LyricsLookup, track: TrackInfo, attempt: Int) -> LyricsLookup {
        if attempt > 1 {
            log(.default, "lyrics lookup recovered after \(attempt) attempts")
        }
        store(lookup, track: track)
        return lookup
    }

    private static func request(for track: TrackInfo) -> URLRequest? {
        let components = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
        ]
        if !track.album.isEmpty { items.append(URLQueryItem(name: "album_name", value: track.album)) }
        // A duration outside 1...3600 s is left out, and so is one that isn't a number.
        if track.duration.isFinite, (1...3600).contains(track.duration.rounded()) {
            items.append(URLQueryItem(name: "duration", value: String(Int(track.duration.rounded()))))
        }
        guard var components else { return nil }
        components.queryItems = items
        // A plus in a title would otherwise read as a space on the server.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func lookup(data: Data, response: HTTPURLResponse) -> LyricsLookup? {
        guard response.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true,
            let record = try? JSONDecoder().decode(Record.self, from: data)
        else { return nil }
        if record.instrumental == true { return .instrumental }
        guard let synced = record.syncedLyrics, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .noSyncedLyrics }
        return .found(id: record.id, synced: synced)
    }

    private func cacheFile(_ track: TrackInfo) -> URL? {
        guard let folder = track.storageFolderName else { return nil }
        return cacheDirectory?.appending(path: folder, directoryHint: .isDirectory).appending(path: "lyrics.json")
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func cached(_ track: TrackInfo) -> LyricsLookup? {
        guard let file = cacheFile(track), let data = try? Data(contentsOf: file),
            let entry = try? Self.decoder().decode(CacheEntry.self, from: data)
        else { return nil }
        if entry.lookup == .notFound, now().timeIntervalSince(entry.fetched) > Self.notFoundLifetime { return nil }
        return entry.lookup
    }

    private func store(_ lookup: LyricsLookup, track: TrackInfo) {
        guard let file = cacheFile(track) else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(CacheEntry(fetched: now(), lookup: lookup)).write(to: file, options: .atomic)
        } catch {
            log(.error, "lyrics cache write failed: \(lyricsLogText(for: error))")
        }
    }
}
