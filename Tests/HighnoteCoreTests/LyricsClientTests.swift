import Foundation
import Synchronization
import Testing

@testable import HighnoteCore

/// Replays a queue of replies and records the requests it was asked for.
private final class FakeTransport: HTTPTransport {
    enum Reply {
        case failure(URLError.Code)
        case error(any Error)
        case response(status: Int, headers: [String: String], body: String)
    }

    private struct State {
        var replies: [Reply]
        var requests: [URLRequest] = []
    }

    private let state: Mutex<State>

    init(_ replies: [Reply]) {
        state = Mutex(State(replies: replies))
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply = state.withLock { state -> Reply? in
            state.requests.append(request)
            return state.replies.isEmpty ? nil : state.replies.removeFirst()
        }
        switch reply {
        case .failure(let code):
            throw URLError(code)
        case .error(let error)?:
            throw error
        case .response(let status, let headers, let body)?:
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            return (Data(body.utf8), response)
        case nil:
            Issue.record("an unexpected request to \(request.url?.absoluteString ?? "")")
            throw URLError(.badServerResponse)
        }
    }
}

private func json(_ body: String) -> FakeTransport.Reply {
    .response(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: body)
}

@MainActor
@Suite struct LyricsClientTests {
    private let cache = FileManager.default.temporaryDirectory.appending(path: "highnote-lyrics-\(UUID().uuidString)")

    private func tidy() {
        try? FileManager.default.removeItem(at: cache)
    }

    @Test func retriesHonoringRetryAfterThenCachesTheLyrics() async throws {
        defer { tidy() }
        let track = TrackInfo(
            title: "Rock + Roll & More", artist: "The Placeholder Band", album: "Test Fixtures", duration: 215.4,
            persistentID: "4C414E5445524E31")
        let transport = FakeTransport([
            .failure(.timedOut),
            .response(status: 503, headers: ["Retry-After": "7"], body: "<html>busy</html>"),
            json(#"{"id":7,"instrumental":false,"syncedLyrics":"[00:01.00]la la"}"#),
        ])
        var sleeps: [Double] = []
        let client = LyricsClient(
            cacheDirectory: cache, transport: transport, sleep: { sleeps.append($0) }, jitter: { 0.1 })

        let lookup = await client.lyrics(for: track)
        #expect(lookup == .found(id: 7, synced: "[00:01.00]la la"))
        #expect(sleeps.count == 2)
        #expect(abs(sleeps[0] - 1.1) < 1e-9)
        #expect(abs(sleeps[1] - 7.7) < 1e-9)

        let request = try #require(transport.requests.last)
        let query = try #require(request.url?.query)
        #expect(query.contains("track_name=Rock%20%2B%20Roll%20%26%20More"))
        #expect(query.contains("duration=215"))
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Highnote/0.2.0")

        // A second client on the same directory never goes to the network.
        let second = LyricsClient(cacheDirectory: cache, transport: FakeTransport([]))
        #expect(await second.lyrics(for: track) == lookup)
    }

    @Test func notFoundIsNotRetriedAndExpiresAfterAWeek() async throws {
        defer { tidy() }
        let track = TrackInfo(
            title: "Lantern Weather", artist: "The Placeholder Band", album: "", duration: 215, persistentID: nil)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var current = start
        let notFound = FakeTransport.Reply.response(status: 404, headers: [:], body: #"{"code":404}"#)

        let first = FakeTransport([notFound])
        let client = LyricsClient(cacheDirectory: cache, transport: first, sleep: { _ in }, now: { current })
        #expect(await client.lyrics(for: track) == .notFound)
        #expect(first.requests.count == 1)
        #expect(first.requests[0].url?.query?.contains("album_name") == false)

        current = start.addingTimeInterval(6 * 86400)
        let sixDays = FakeTransport([])
        let cached = LyricsClient(cacheDirectory: cache, transport: sixDays, sleep: { _ in }, now: { current })
        #expect(await cached.lyrics(for: track) == .notFound)
        #expect(sixDays.requests.isEmpty)

        current = start.addingTimeInterval(8 * 86400)
        let eightDays = FakeTransport([notFound])
        let expired = LyricsClient(cacheDirectory: cache, transport: eightDays, sleep: { _ in }, now: { current })
        #expect(await expired.lyrics(for: track) == .notFound)
        #expect(eightDays.requests.count == 1)
    }

    @Test func aLookupThatKeepsFailingGivesUpWithoutCachingAnything() async throws {
        defer { tidy() }
        let track = TrackInfo(title: "Lantern Weather", artist: "The Placeholder Band", album: "", duration: 215, persistentID: nil)
        let transport = FakeTransport(Array(repeating: .failure(.notConnectedToInternet), count: 5))
        var sleeps: [Double] = []
        let client = LyricsClient(
            cacheDirectory: cache, transport: transport, sleep: { sleeps.append($0) }, jitter: { 0 })

        #expect(await client.lyrics(for: track) == nil)
        #expect(transport.requests.count == 5)
        #expect(sleeps == [1, 2, 4, 8])
        #expect(!FileManager.default.fileExists(atPath: cache.path))
    }

    @Test func aSongWhoseIDWouldEscapeTheCacheIsLookedUpButNotCached() async throws {
        defer { tidy() }
        let songs = cache.appending(path: "Songs")
        let track = TrackInfo(
            title: "Odd", artist: "The Placeholder Band", album: "", duration: 215, persistentID: "../escape")
        let transport = FakeTransport([.response(status: 404, headers: [:], body: "")])
        let client = LyricsClient(cacheDirectory: songs, transport: transport, sleep: { _ in })

        #expect(await client.lyrics(for: track) == .notFound)
        #expect(transport.requests.count == 1)
        #expect(!FileManager.default.fileExists(atPath: cache.appending(path: "escape").path))
        #expect(!FileManager.default.fileExists(atPath: songs.path))
    }

    @Test func logLinesNeverHoldTheSongOrAPath() async throws {
        defer { tidy() }
        let track = TrackInfo(
            title: "Secret Title", artist: "Private Artist", album: "Hidden Album", duration: 215, persistentID: "ABC")
        let url = "https://lrclib.net/api/get?track_name=Secret%20Title&artist_name=Private%20Artist&album_name=Hidden%20Album"
        func urlError(_ code: URLError.Code) -> any Error {
            URLError(
                code,
                userInfo: [
                    NSURLErrorFailingURLStringErrorKey: url, NSURLErrorFailingURLErrorKey: URL(string: url)!,
                    NSLocalizedDescriptionKey: "failed for \(url)",
                ])
        }
        // A cache directory that can't be created, so the write fails with an error that names its path.
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let blocked = cache.appending(path: "blocked-by-a-file")
        try Data().write(to: blocked)

        // The first lookup retries a timeout, then meets an error that isn't retried.
        var lines: [String] = []
        let transport = FakeTransport([
            .error(urlError(.timedOut)), .error(urlError(.secureConnectionFailed)),
            .response(status: 404, headers: [:], body: ""),
        ])
        let client = LyricsClient(
            cacheDirectory: blocked, transport: transport, sleep: { _ in }, jitter: { 0 }, log: { lines.append($1) })
        #expect(await client.lyrics(for: track) == nil)
        // The second meets a plain not-found and then can't write it to the cache.
        #expect(await client.lyrics(for: track) == .notFound)

        #expect(lines.count >= 3)
        for line in lines {
            for secret in ["Secret", "Private", "Hidden", "lrclib", "blocked-by-a-file", NSHomeDirectory(), cache.path] {
                #expect(!line.contains(secret), "\(line) holds \(secret)")
            }
        }
        #expect(lines.contains { $0.contains("-1200") })
    }

    @Test(arguments: ["inf", "1e30", "86400", "nan", "-5"])
    func aHugeOrOddRetryAfterSleepsAtMostAMinute(_ header: String) async throws {
        defer { tidy() }
        let track = TrackInfo(title: "Lantern Weather", artist: "The Placeholder Band", album: "", duration: 215, persistentID: nil)
        let transport = FakeTransport([
            .response(status: 429, headers: ["Retry-After": header], body: ""),
            json(#"{"id":7,"instrumental":false,"syncedLyrics":"[00:01.00]la la"}"#),
        ])
        var sleeps: [Double] = []
        let client = LyricsClient(
            cacheDirectory: nil, transport: transport, sleep: { sleeps.append($0) }, jitter: { 0.1 })

        #expect(await client.lyrics(for: track) == .found(id: 7, synced: "[00:01.00]la la"))
        #expect(sleeps.count == 1)
        #expect(sleeps[0] > 0 && sleeps[0] <= 60 * 1.1 + 1e-9)
    }

    @Test(arguments: [Double.infinity, .nan, 1e30, 0])
    func aDurationThatIsNotUsableIsLeftOutOfTheQuery(_ duration: Double) async throws {
        let track = TrackInfo(title: "Lantern Weather", artist: "The Placeholder Band", album: "", duration: duration, persistentID: nil)
        let transport = FakeTransport([.response(status: 404, headers: [:], body: "")])
        let client = LyricsClient(cacheDirectory: nil, transport: transport)
        #expect(await client.lyrics(for: track) == .notFound)
        #expect(try #require(transport.requests.first?.url?.query).contains("duration") == false)
    }
}
