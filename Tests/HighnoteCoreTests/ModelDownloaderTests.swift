import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import HighnoteCore

/// Serves a payload by range, after replaying a script of failures, and records what it was asked for.
private final class FakeRangeTransport: RangeTransport {
    enum Step {
        case failure(URLError.Code)
        case status(Int, headers: [String: String])
        /// A 200 with the whole payload, as a server that ignores `Range` sends.
        case wholeFile
    }

    private struct State {
        var script: [Step]
        var ranges: [ClosedRange<Int64>] = []
    }

    private let payload: Data
    private let delay: Duration
    private let state: Mutex<State>

    /// `delay` is how long each request takes.
    init(payload: Data, script: [Step] = [], delay: Duration = .zero) {
        self.payload = payload
        self.delay = delay
        state = Mutex(State(script: script))
    }

    var ranges: [ClosedRange<Int64>] { state.withLock { $0.ranges } }

    func get(_ url: URL, range: ClosedRange<Int64>, userAgent: String) async throws -> (Data, HTTPURLResponse) {
        let step = state.withLock { state -> Step? in
            state.ranges.append(range)
            return state.script.isEmpty ? nil : state.script.removeFirst()
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        func response(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        }
        switch step {
        case .failure(let code)?:
            throw URLError(code)
        case .status(let status, let headers)?:
            return (Data(), response(status, headers))
        case .wholeFile?:
            return (payload, response(200, [:]))
        case nil:
            let end = min(range.upperBound, Int64(payload.count) - 1)
            let body = payload.subdata(in: Int(range.lowerBound)..<Int(end) + 1)
            let headers = ["Content-Range": "bytes \(range.lowerBound)-\(end)/\(payload.count)"]
            return (body, response(206, headers))
        }
    }
}

/// What the installer was handed, since the downloader deletes the file afterward.
private final class InstallRecorder: Sendable {
    private let state = Mutex<[String]>([])

    var hashes: [String] { state.withLock { $0 } }

    func install(_ file: URL, _ directory: URL) async throws {
        let digest = SHA256.hash(data: try Data(contentsOf: file))
        state.withLock { $0.append(digest.map { String(format: "%02x", $0) }.joined()) }
        // What a real install leaves behind.
        try Data().write(to: directory.appending(path: Rig.installedMarker))
    }
}

/// Values appended from a `@Sendable` closure.
private final class Collected<Element: Sendable>: Sendable {
    private let state = Mutex<[Element]>([])

    func add(_ element: Element) { state.withLock { $0.append(element) } }
    var all: [Element] { state.withLock { $0 } }
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private final class Rig: Sendable {
    static let installedMarker = "installed"

    let size: Int

    let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-model-\(UUID().uuidString)")
    let payload: Data
    let pin: DownloadPin
    let recorder = InstallRecorder()
    let sleeps = Collected<Double>()
    let logs = Collected<String>()

    /// A payload of `size` bytes from a seeded generator, 3 MiB by default.
    init(size: Int = 3 * 1024 * 1024) {
        self.size = size
        var generator = SeededGenerator(seed: 42)
        let words = (0..<size / 8).map { _ in generator.next() }
        payload = words.withUnsafeBytes { Data($0) }
        pin = DownloadPin(
            url: URL(string: "https://example.invalid/model.zip")!, size: Int64(size), sha256: sha256(payload),
            partName: "model.zip.part")
    }

    var part: URL { directory.appending(path: pin.partName) }
    var marker: URL { directory.appending(path: Self.installedMarker) }

    /// A downloader that records its sleeps unless `sleep` says what to do instead.
    func downloader(_ transport: FakeRangeTransport, sleep: (@Sendable (Double) async -> Void)? = nil) -> ModelDownloader {
        let sleeps = sleeps
        let logs = logs
        let recorder = recorder
        return ModelDownloader(
            pin: pin, directory: directory, transport: transport,
            sleep: sleep ?? { seconds in sleeps.add(seconds) }, jitter: { 0.1 },
            log: { _, text in logs.add(text) },
            install: { file, directory in try await recorder.install(file, directory) },
            isInstalled: { FileManager.default.fileExists(atPath: $0.appending(path: Rig.installedMarker).path) })
    }

    func tidy() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite struct ModelDownloaderTests {
    /// Takes a folder's download lock the way another downloader would.
    private static func hold(_ lockFile: URL) throws -> DirectoryLock {
        guard case .acquired(let lock) = DirectoryLock.tryAcquire(lockFile) else { throw CocoaError(.fileLocking) }
        return lock
    }

    @Test func retriesHonoringRetryAfterThenInstalls() async {
        let rig = Rig()
        defer { rig.tidy() }
        let transport = FakeRangeTransport(
            payload: rig.payload,
            script: [.failure(.timedOut), .status(503, headers: ["Retry-After": "5"])])

        let failure = await rig.downloader(transport).run { _ in }

        #expect(failure == nil)
        // The first wait is the doubling backoff's 1 s, and the second is the server's 5 s, where the backoff would
        // say 2 s. Each is stretched by 10%.
        let sleeps = rig.sleeps.all
        #expect(sleeps.count == 2 && abs(sleeps[0] - 1.1) < 1e-9 && abs(sleeps[1] - 5.5) < 1e-9, "\(sleeps)")
        #expect(transport.ranges.count == 3)
        #expect(rig.recorder.hashes == [rig.pin.sha256])
        #expect(rig.logs.all.contains("vocal model download recovered after 3 attempts"))
        #expect(!FileManager.default.fileExists(atPath: rig.part.path))
    }

    @Test func resumesFromThePart() async throws {
        let rig = Rig()
        defer { rig.tidy() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        try rig.payload.prefix(1_572_864).write(to: rig.part)
        let transport = FakeRangeTransport(payload: rig.payload)

        let failure = await rig.downloader(transport).run { _ in }

        #expect(failure == nil)
        #expect(transport.ranges.first?.lowerBound == 1_572_864)
        #expect(rig.recorder.hashes == [rig.pin.sha256])
    }

    @Test func aServerThatIgnoresTheRangeStartsOver() async throws {
        let rig = Rig()
        defer { rig.tidy() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        try rig.payload.prefix(1_048_576).write(to: rig.part)
        let transport = FakeRangeTransport(payload: rig.payload, script: [.wholeFile])

        let failure = await rig.downloader(transport).run { _ in }

        #expect(failure == nil)
        #expect(rig.recorder.hashes == [rig.pin.sha256])
    }

    @Test func aCorruptDownloadIsDeletedAndNotInstalled() async {
        let rig = Rig()
        defer { rig.tidy() }
        var flipped = rig.payload
        flipped[1_000_000] ^= 0xFF
        let transport = FakeRangeTransport(payload: flipped)

        let failure = await rig.downloader(transport).run { _ in }

        #expect(failure == .checksum)
        #expect(rig.recorder.hashes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.part.path))
    }

    @Test func aSecondDownloaderWaitsForTheLockThenDownloads() async throws {
        let rig = Rig()
        defer { rig.tidy() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        let lockFile = rig.directory.appending(path: rig.pin.partName + ".lock")
        let held = try Self.hold(lockFile)
        let looks = Collected<Int64>()
        let heldLock = Mutex<DirectoryLock?>(held)
        let transport = FakeRangeTransport(payload: rig.payload)

        // The first holder lets go on the second downloader's third look.
        let downloader = rig.downloader(transport, sleep: { _ in
            looks.add(0)
            if looks.all.count == 3 { heldLock.withLock { $0?.release(); $0 = nil } }
        })
        let failure = await downloader.run { _ in }

        #expect(failure == nil)
        #expect(looks.all.count == 3)
        #expect(rig.logs.all.filter { $0 == "vocal model download already in progress; waiting for it" }.count == 1)
        #expect(rig.recorder.hashes == [rig.pin.sha256])
    }

    @Test func aSecondDownloaderGivesUpWhenThePartStopsGrowing() async throws {
        let rig = Rig()
        defer { rig.tidy() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        let held = try Self.hold(rig.directory.appending(path: rig.pin.partName + ".lock"))
        defer { held.release() }
        try rig.payload.prefix(100_000).write(to: rig.part)
        let waits = Collected<Double>()
        let transport = FakeRangeTransport(payload: rig.payload)

        let failure = await rig.downloader(transport, sleep: { waits.add($0) }).run { _ in }

        // The first look sees the part's size, and the next 150 find it unchanged: five minutes of two-second waits.
        #expect(failure == .network)
        #expect(waits.all.count == 150)
        #expect(transport.ranges.isEmpty)
        #expect(rig.logs.all.contains("vocal model download gave up waiting for another download"))
    }

    @Test func aSecondDownloaderCountsOnlyTheTimeThePartStaysTheSame() async throws {
        let rig = Rig()
        defer { rig.tidy() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        let heldLock = Mutex<DirectoryLock?>(try Self.hold(rig.directory.appending(path: rig.pin.partName + ".lock")))
        let waits = Collected<Double>()
        let transport = FakeRangeTransport(payload: rig.payload)
        let part = rig.part
        let payload = rig.payload

        // The holder is quiet for 100 looks, adds a byte to the part on each of the next 200, is quiet for 99 more, and
        // lets go on the 400th. Neither quiet stretch is five minutes, and together they are.
        let failure = await rig.downloader(transport, sleep: { seconds in
            waits.add(seconds)
            let looks = waits.all.count
            if looks > 100 && looks <= 300 { try? payload.prefix(looks).write(to: part) }
            if looks == 400 { heldLock.withLock { $0?.release(); $0 = nil } }
        }).run { _ in }

        #expect(waits.all.count == 400)
        #expect(failure == nil)
        #expect(rig.recorder.hashes == [rig.pin.sha256])
    }

    @Test func aSecondDownloaderPicksUpTheModelTheFirstInstalled() async throws {
        let rig = Rig()
        defer { rig.tidy() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        let lockFile = rig.directory.appending(path: rig.pin.partName + ".lock")
        let held = try Self.hold(lockFile)
        defer { held.release() }
        let marker = rig.marker
        let transport = FakeRangeTransport(payload: rig.payload)

        let downloader = rig.downloader(transport, sleep: { _ in try? Data().write(to: marker) })
        let failure = await downloader.run { _ in }

        #expect(failure == nil)
        #expect(transport.ranges.isEmpty)
        #expect(rig.recorder.hashes.isEmpty)
    }

    @Test func aModelThatIsAlreadyInstalledDeletesTheLeftoverPart() async throws {
        let rig = Rig()
        defer { rig.tidy() }
        try FileManager.default.createDirectory(at: rig.directory, withIntermediateDirectories: true)
        try rig.payload.prefix(100_000).write(to: rig.part)
        try Data().write(to: rig.marker)
        let transport = FakeRangeTransport(payload: rig.payload)

        let failure = await rig.downloader(transport).run { _ in }

        #expect(failure == nil)
        #expect(transport.ranges.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.part.path))
    }

    @Test func twoDownloadsInOneFolderInstallOnce() async {
        // Four ranges each, 20 ms apiece, so without the lock the two would write the part together.
        let rig = Rig(size: 28 * 1024 * 1024)
        defer { rig.tidy() }
        let first = FakeRangeTransport(payload: rig.payload, delay: .milliseconds(20))
        let second = FakeRangeTransport(payload: rig.payload, delay: .milliseconds(20))
        let one = rig.downloader(first, sleep: { _ in try? await Task.sleep(for: .milliseconds(5)) })
        let two = rig.downloader(second, sleep: { _ in try? await Task.sleep(for: .milliseconds(5)) })

        async let a = one.run { _ in }
        async let b = two.run { _ in }
        let failures = await [a, b]

        #expect(failures == [nil, nil])
        #expect(rig.recorder.hashes == [rig.pin.sha256])
        #expect(first.ranges.isEmpty != second.ranges.isEmpty, "only one of them downloads")
        #expect(!FileManager.default.fileExists(atPath: rig.part.path))
    }

    @Test func aRangeLandsWhereTheDownloaderExpectsIt() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "highnote-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let part = directory.appending(path: "part")
        try Data(repeating: 1, count: 100).write(to: part)

        // A file longer than the offset is cut back to it first, and one that is shorter can't happen.
        try ModelDownloader.write(Data(repeating: 2, count: 30), to: part, at: 60)
        let written = try Data(contentsOf: part)
        #expect(written.count == 90)
        #expect(written.prefix(60).allSatisfy { $0 == 1 } && written.suffix(30).allSatisfy { $0 == 2 })
    }
}

@Suite struct VocalModelInstallTests {
    /// Zips a fake package with `files` (relative path to contents), the symbolic links and extra top-level
    /// entries given, and tries to install it with weights of 1,000 bytes. Returns what is left in the folder it
    /// was installed into.
    private func installRejected(
        files: [String: Data], links: [String: String] = [:], extras: [String: Data] = [:]
    ) async throws -> [String] {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "highnote-install-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let source = root.appending(path: "source")
        let package = source.appending(path: "htdemucs.mlpackage")
        for (path, contents) in files {
            let file = package.appending(path: path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: file)
        }
        for (path, target) in links {
            try manager.createSymbolicLink(atPath: package.appending(path: path).path, withDestinationPath: target)
        }
        for (path, contents) in extras { try contents.write(to: source.appending(path: path)) }
        let zip = root.appending(path: "package.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", source.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)
        let models = root.appending(path: "models")
        try manager.createDirectory(at: models, withIntermediateDirectories: true)

        // The layout check is what stops it. Core ML aborts the whole process on a package it can't read.
        await #expect {
            try await VocalModelInstall.install(zip: zip, into: models, weightBytes: 1000)
        } throws: { error in
            (error as? CocoaError)?.code == .fileReadCorruptFile
        }
        return try manager.contentsOfDirectory(atPath: models.path)
    }

    private static let validFiles: [String: Data] = [
        "Manifest.json": Data("{}".utf8), "Data/com.apple.CoreML/model.mlmodel": Data("model".utf8),
        "Data/com.apple.CoreML/weights/weight.bin": Data(repeating: 1, count: 1000),
    ]

    @Test func aPackageWithoutItsWeightsIsNotInstalled() async throws {
        let left = try await installRejected(files: [
            "Manifest.json": Data("{}".utf8), "Data/com.apple.CoreML/model.mlmodel": Data("model".utf8),
        ])
        // No compiled model, and no staging folder.
        #expect(left.isEmpty)
    }

    @Test func weightsOfTheWrongSizeAreNotInstalled() async throws {
        var files = Self.validFiles
        files["Data/com.apple.CoreML/weights/weight.bin"] = Data(repeating: 1, count: 999)
        #expect(try await installRejected(files: files).isEmpty)
    }

    @Test func aSymbolicLinkInThePackageIsNotInstalled() async throws {
        // A link in the place of a file the package needs.
        var files = Self.validFiles
        files["Manifest.json"] = nil
        let left = try await installRejected(files: files, links: ["Manifest.json": "/etc/hosts"])
        #expect(left.isEmpty)
    }

    @Test func anEntryBesideThePackageIsNotInstalled() async throws {
        let left = try await installRejected(files: Self.validFiles, extras: ["notes.txt": Data("x".utf8)])
        #expect(left.isEmpty)
    }

    @Test func aFileOfTheWrongNameInThePackageIsNotInstalled() async throws {
        var files = Self.validFiles
        files["Data/com.apple.CoreML/weights/other.bin"] = Data("x".utf8)
        #expect(try await installRejected(files: files).isEmpty)
    }

    @Test func foldersLeftByACrashAreCleanedAndFreshOnesAreNot() async throws {
        let manager = FileManager.default
        let models = manager.temporaryDirectory.appending(path: "highnote-stale-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: models) }
        try manager.createDirectory(at: models, withIntermediateDirectories: true)
        let old = models.appending(path: "htdemucs-a914c07.staging-OLD")
        let oldCopy = models.appending(path: "htdemucs-a914c07.installing-OLD")
        let fresh = models.appending(path: "htdemucs-a914c07.staging-FRESH")
        for folder in [old, oldCopy, fresh] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        let twoHoursAgo = Date(timeIntervalSinceNow: -7200)
        try manager.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: old.path)
        try manager.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: oldCopy.path)

        // A zip that isn't one fails after the clean-up has run.
        let notAZip = models.appending(path: "nothing.zip")
        try Data("not a zip".utf8).write(to: notAZip)
        await #expect(throws: (any Error).self) { try await VocalModelInstall.install(zip: notAZip, into: models) }

        #expect(!manager.fileExists(atPath: old.path) && !manager.fileExists(atPath: oldCopy.path))
        #expect(manager.fileExists(atPath: fresh.path))
    }
}
