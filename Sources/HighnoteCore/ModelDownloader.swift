import CoreML
import CryptoKit
import Foundation
import os
import Synchronization

/// Fetches one byte range of a file.
public protocol RangeTransport: Sendable {
    func get(_ url: URL, range: ClosedRange<Int64>, userAgent: String) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionRangeTransport: RangeTransport {
    public init() {}

    public func get(_ url: URL, range: ClosedRange<Int64>, userAgent: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public enum VocalModelFailure: Sendable, Equatable {
    case network
    case checksum
    case install(Int)
    case load(Int)
}

public enum VocalModelStatus: Sendable, Equatable {
    case missing
    case downloading(received: Int64)
    case installing
    case ready
    case failed(VocalModelFailure)
}

/// A file to download: where it is, how big it is, what its SHA-256 must be, and the name its unfinished copy has
/// in the download folder.
public struct DownloadPin: Sendable {
    public var url: URL
    public var size: Int64
    public var sha256: String
    public var partName: String

    public init(url: URL, size: Int64, sha256: String, partName: String) {
        self.url = url
        self.size = size
        self.sha256 = sha256
        self.partName = partName
    }

    public static let vocalModel = DownloadPin(
        url: VocalModelPin.url, size: VocalModelPin.size, sha256: VocalModelPin.sha256, partName: VocalModelPin.partName)
}

/// Downloads a pinned file in 8 MiB ranges, resuming from what is already on disk, then checks its SHA-256 and
/// installs it. Nothing it logs holds a path or a URL.
public final class ModelDownloader: Sendable {
    /// The request names a generic client only.
    public static let userAgent = "RangeFetch/1.0"

    static let rangeBytes: Int64 = 8 * 1024 * 1024
    static let maxAttempts = 5
    private static let maxBackoff = 30.0
    private static let maxRetryAfter = 60.0
    private static let logger = Logger(subsystem: "io.github.childish-sambino.highnote", category: "model")

    private static func writeToSystemLog(_ level: OSLogType, _ text: String) {
        logger.log(level: level, "\(text, privacy: .public)")
    }

    private let pin: DownloadPin
    private let directory: URL
    private let transport: any RangeTransport
    private let sleep: @Sendable (Double) async -> Void
    private let jitter: @Sendable () -> Double
    private let log: @Sendable (OSLogType, String) -> Void
    private let install: @Sendable (URL, URL) async throws -> Void
    private let isInstalled: @Sendable (URL) -> Bool

    /// `install` gets the downloaded file and `directory`. `log` receives each log line. Without one, the lines go to
    /// the system log. `isInstalled` says whether the model is in `directory` already, which by default is whether
    /// the vocal model's compiled folder is.
    public init(
        pin: DownloadPin = .vocalModel, directory: URL, transport: any RangeTransport = URLSessionRangeTransport(),
        sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        jitter: @escaping @Sendable () -> Double = { .random(in: 0...0.3) },
        log: (@Sendable (OSLogType, String) -> Void)? = nil,
        install: @escaping @Sendable (URL, URL) async throws -> Void = VocalModelInstall.install,
        isInstalled: (@Sendable (URL) -> Bool)? = nil
    ) {
        self.pin = pin
        self.directory = directory
        self.transport = transport
        self.sleep = sleep
        self.jitter = jitter
        self.log = log ?? Self.writeToSystemLog
        self.install = install
        self.isInstalled = isInstalled ?? { directory in
            FileManager.default.fileExists(atPath: directory.appending(path: VocalModelPin.installName).path)
        }
    }

    /// What one request for a range came to.
    private enum Reply {
        case data(Data, wholeFile: Bool)
        case retry(String, retryAfter: Double?)
        case stop(String)
    }

    /// How long a downloader waits between looks at a lock another one holds.
    private static let lockPollSeconds = 2.0
    /// A waiting downloader gives up when the part file hasn't grown for this long, since the holder is stuck.
    static let lockStallSeconds = 300.0

    /// Downloads, verifies, and installs. `progress` gets the bytes on disk after each range. Returns nil on
    /// success, including when another download finished the install first.
    ///
    /// One download at a time runs in a folder: an exclusive `flock` on a lock file there is held for the whole of
    /// `run`. A second downloader that finds it held says so in the log, reports the other one's progress, and
    /// looks again every two seconds without blocking a thread. It goes on when the lock frees, or returns when the
    /// model turns up installed, or gives up with `.network` after five minutes in which the part file hasn't grown.
    /// The kernel drops a lock when its holder dies, so a crash leaves nothing stale.
    public func run(progress: @Sendable (Int64) -> Void) async -> VocalModelFailure? {
        let part = directory.appending(path: pin.partName)
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            log(.error, "vocal model download couldn't prepare its folder: \(lyricsLogText(for: error))")
            return .install((error as NSError).code)
        }

        let lockFile = directory.appending(path: pin.partName + ".lock")
        var lock: DirectoryLock?
        var announced = false
        var lastSize: Int64 = -1
        var stalledSeconds = 0.0
        while lock == nil {
            switch DirectoryLock.tryAcquire(lockFile) {
            case .acquired(let acquired):
                lock = acquired
            case .failed(let code):
                log(.error, "vocal model download couldn't take its lock: error \(code)")
                return .install(Int(code))
            case .busy:
                if isInstalled(directory) { return nil }
                if !announced {
                    log(.default, "vocal model download already in progress; waiting for it")
                    announced = true
                }
                let size = Self.size(of: part)
                progress(size)
                if size > lastSize {
                    lastSize = size
                    stalledSeconds = 0
                } else {
                    stalledSeconds += Self.lockPollSeconds
                }
                guard stalledSeconds < Self.lockStallSeconds else {
                    log(.error, "vocal model download gave up waiting for another download")
                    return .network
                }
                guard !Task.isCancelled else { return .network }
                await sleep(Self.lockPollSeconds)
            }
        }
        defer { lock?.release() }

        // Another download may have finished while this one waited, and a part it left is no use.
        if isInstalled(directory) {
            try? manager.removeItem(at: part)
            return nil
        }

        var received: Int64
        do {
            received = Self.size(of: part)
            if received > pin.size {
                try manager.removeItem(at: part)
                received = 0
            }
        } catch {
            log(.error, "vocal model download couldn't prepare its folder: \(lyricsLogText(for: error))")
            return .install((error as NSError).code)
        }
        progress(received)

        while received < pin.size {
            let end = min(received + Self.rangeBytes, pin.size) - 1
            var attempt = 0
            var reply: Reply
            while true {
                attempt += 1
                reply = await fetch(received...end)
                guard case .retry(let reason, let retryAfter) = reply else { break }
                guard attempt < Self.maxAttempts else {
                    log(.error, "vocal model download gave up")
                    return .network
                }
                let delay = HTTPRetry.delay(
                    attempt: attempt, retryAfter: retryAfter, maxBackoff: Self.maxBackoff,
                    maxRetryAfter: Self.maxRetryAfter, jitter: jitter())
                log(
                    .default,
                    "vocal model download failed (attempt \(attempt) of \(Self.maxAttempts)): \(reason); retrying in \(String(format: "%.1f", delay)) s"
                )
                await sleep(delay)
            }
            switch reply {
            case .data(let data, let wholeFile):
                if attempt > 1 { log(.default, "vocal model download recovered after \(attempt) attempts") }
                do {
                    try Self.write(data, to: part, at: wholeFile ? 0 : received)
                } catch {
                    log(.error, "vocal model download couldn't save: \(lyricsLogText(for: error))")
                    return .install((error as NSError).code)
                }
                received = wholeFile ? Int64(data.count) : received + Int64(data.count)
                progress(received)
            case .stop(let reason):
                log(.error, "vocal model download stopped: \(reason)")
                return .network
            case .retry:
                return .network
            }
        }

        guard await Self.hash(of: part)?.lowercased() == pin.sha256.lowercased() else {
            log(.error, "vocal model download didn't match its checksum")
            try? manager.removeItem(at: part)
            return .checksum
        }

        do {
            try await install(part, directory)
        } catch {
            log(.error, "vocal model install failed: \(lyricsLogText(for: error))")
            try? manager.removeItem(at: part)
            return .install((error as NSError).code)
        }
        try? manager.removeItem(at: part)
        return nil
    }

    private func fetch(_ range: ClosedRange<Int64>) async -> Reply {
        do {
            let (data, response) = try await transport.get(pin.url, range: range, userAgent: Self.userAgent)
            switch response.statusCode {
            case 206:
                guard let served = Self.contentRange(response), served.range.lowerBound == range.lowerBound,
                    served.range.upperBound <= range.upperBound, Int64(data.count) == Int64(served.range.count),
                    served.total == nil || served.total == pin.size
                else { return .retry("unexpected range in reply", retryAfter: nil) }
                return .data(data, wholeFile: false)
            case 200:
                // The server ignored the range and sent the whole file.
                guard Int64(data.count) == pin.size else { return .retry("HTTP 200 with the wrong length", retryAfter: nil) }
                return .data(data, wholeFile: true)
            case 416:
                // The range starts past the end of what the server has, so the part holds more than a start of this
                // file. It is deleted and the download stops, and the next run starts over. A part already at full
                // size never gets here, since the loop asks for ranges only while the part is short.
                try? FileManager.default.removeItem(at: directory.appending(path: pin.partName))
                return .stop("HTTP 416")
            case let status where HTTPRetry.retriedStatuses.contains(status):
                return .retry("HTTP \(status)", retryAfter: HTTPRetry.retryAfter(response))
            case let status:
                return .stop("HTTP \(status)")
            }
        } catch let error as URLError where HTTPRetry.retriedErrors.contains(error.code) {
            return .retry(lyricsLogText(for: error), retryAfter: nil)
        } catch {
            return .stop(lyricsLogText(for: error))
        }
    }

    /// The bytes and total a `Content-Range: bytes a-b/total` header names. A total of `*` is nil.
    private static func contentRange(_ response: HTTPURLResponse) -> (range: ClosedRange<Int64>, total: Int64?)? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"), header.hasPrefix("bytes ") else { return nil }
        let parts = header.dropFirst("bytes ".count).split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let ends = parts[0].split(separator: "-").compactMap { Int64($0) }
        guard ends.count == 2, ends[0] >= 0, ends[1] >= ends[0] else { return nil }
        return (ends[0]...ends[1], Int64(parts[1]))
    }

    private static func size(of file: URL) -> Int64 {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber
        return size?.int64Value ?? 0
    }

    /// Writes `data` at `offset` and cuts the file there first, so a range lands where the downloader expects it
    /// whatever else is in the file. The file grows only by whole writes of the file's own bytes, so what a crash
    /// leaves is always a start of the file.
    static func write(_ data: Data, to part: URL, at offset: Int64) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: part.path), !manager.createFile(atPath: part.path, contents: nil) {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    /// The SHA-256 of a file as lowercase hex, read in 4 MiB pieces off the caller's thread.
    private static func hash(of file: URL) async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                // At the end of the file, `read` gives nil or an empty chunk.
                let chunk: Data?
                do {
                    chunk = try handle.read(upToCount: 4 * 1024 * 1024)
                } catch {
                    return nil
                }
                guard let chunk, !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}

/// An exclusive `flock` on a file, held until `release` or until the process ends.
final class DirectoryLock: Sendable {
    enum Attempt {
        case acquired(DirectoryLock)
        case busy
        case failed(Int32)
    }

    private let descriptor: Mutex<Int32>

    private init(descriptor: Int32) {
        self.descriptor = Mutex(descriptor)
    }

    /// Takes the lock without waiting. The lock file is created when it is missing and is left in place.
    static func tryAcquire(_ file: URL) -> Attempt {
        let descriptor = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return .failed(errno) }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return .acquired(DirectoryLock(descriptor: descriptor)) }
        let reason = errno
        close(descriptor)
        return reason == EWOULDBLOCK ? .busy : .failed(reason)
    }

    func release() {
        descriptor.withLock { descriptor in
            guard descriptor >= 0 else { return }
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }
    }

    deinit { release() }
}

/// Turns a downloaded `htdemucs.mlpackage.zip` into the compiled model the app loads.
public enum VocalModelInstall {
    private static let packageName = "htdemucs.mlpackage"
    private static let packageFiles: Set<String> = [
        "Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin",
    ]
    private static let packageFolders: Set<String> = ["", "Data", "Data/com.apple.CoreML", "Data/com.apple.CoreML/weights"]
    /// Staging folders and half-installed copies older than this are what a crash left behind.
    private static let staleSeconds = 3600.0
    private static let logger = Logger(subsystem: "io.github.childish-sambino.highnote", category: "model")

    /// Unzips into a staging folder of its own, checks that the zip holds the package and nothing else, compiles
    /// it, and installs the result in `directory` as `VocalModelPin.installName`, replacing any other installed
    /// copy. The compiled folder is moved in under a temporary name and then renamed, so nothing reading
    /// `directory` sees a partial model. The staging folder is removed whether or not it works.
    public static func install(zip: URL, into directory: URL) async throws {
        try await install(zip: zip, into: directory, weightBytes: VocalModelPin.weightBytes)
    }

    static func install(zip: URL, into directory: URL, weightBytes: Int64) async throws {
        let manager = FileManager.default
        removeStaleLeftovers(in: directory)
        let id = UUID().uuidString
        let staging = directory.appending(path: "htdemucs-a914c07.staging-\(id)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        let status = await ditto(zip: zip, into: staging)
        guard status == 0 else {
            logger.error("vocal model install: ditto exited with status \(status, privacy: .public)")
            throw NSError(domain: "HighnoteVocalModelInstall", code: Int(status))
        }
        try checkLayout(of: staging, weightBytes: weightBytes)

        let compiled = try await MLModel.compileModel(at: staging.appending(path: packageName, directoryHint: .isDirectory))
        defer { try? manager.removeItem(at: compiled) }

        let target = directory.appending(path: VocalModelPin.installName, directoryHint: .isDirectory)
        let temporary = directory.appending(path: "htdemucs-a914c07.installing-\(id)", directoryHint: .isDirectory)
        try manager.moveItem(at: compiled, to: temporary)
        defer { try? manager.removeItem(at: temporary) }
        for url in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where url.lastPathComponent.hasPrefix("htdemucs-") && url.pathExtension == "mlmodelc"
            && url.lastPathComponent != VocalModelPin.installName
        {
            try manager.removeItem(at: url)
        }
        if manager.fileExists(atPath: target.path) {
            _ = try manager.replaceItemAt(target, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: target)
        }
    }

    /// Removes staging and half-installed folders that are old enough to be from a run that died.
    private static func removeStaleLeftovers(in directory: URL) {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let urls = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        for url in urls where url.lastPathComponent.hasPrefix("htdemucs-")
            && (url.lastPathComponent.contains(".staging-") || url.lastPathComponent.contains(".installing-"))
        {
            let modified = (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(modified) > staleSeconds { try? manager.removeItem(at: url) }
        }
    }

    /// Requires what the zip extracted to be the package's folders and its three files, with the weights at their
    /// pinned size. Anything else under `staging` fails it, a symbolic link included.
    private static func checkLayout(of staging: URL, weightBytes: Int64) throws {
        let manager = FileManager.default
        var found: Set<String> = []
        var weights: Int64?
        var problems = 0
        // The enumerator may report /private/var for /var, so the folder is resolved first.
        let root = staging.resolvingSymlinksInPath().path + "/"
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        if let files = manager.enumerator(at: staging, includingPropertiesForKeys: keys) {
            for case let url as URL in files {
                let values = try url.resourceValues(forKeys: Set(keys))
                // Only the folder holding the entry is resolved, so a link reads as itself, and a link is neither a
                // regular file nor a folder.
                let path = url.deletingLastPathComponent().resolvingSymlinksInPath().path + "/" + url.lastPathComponent
                guard path.hasPrefix(root) else {
                    problems += 1
                    continue
                }
                let relative = String(path.dropFirst(root.count))
                let inPackage = relative.hasPrefix(packageName + "/") ? String(relative.dropFirst(packageName.count + 1)) : nil
                if values.isDirectory == true {
                    if relative != packageName && !(inPackage.map(packageFolders.contains) ?? false) { problems += 1 }
                } else if values.isRegularFile == true, let inPackage, packageFiles.contains(inPackage) {
                    found.insert(inPackage)
                    if inPackage.hasSuffix("weights/weight.bin") { weights = Int64(values.fileSize ?? 0) }
                } else {
                    problems += 1
                }
            }
        }
        guard problems == 0, found == packageFiles, weights == weightBytes else {
            logger.error(
                "vocal model install: the zip holds \(found.count, privacy: .public) of 3 package files and \(problems, privacy: .public) other entries, or the weights are the wrong size"
            )
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    /// Runs `/usr/bin/ditto -x -k` and returns its exit status.
    private static func ditto(zip: URL, into folder: URL) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                process.arguments = ["-x", "-k", zip.path, folder.path]
                let errors = Pipe()
                process.standardError = errors
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: -1)
                    return
                }
                // Drain stderr so a full pipe can't stall ditto. Its text may hold paths, so it isn't logged.
                _ = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus)
            }
        }
    }
}
