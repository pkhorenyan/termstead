import CryptoKit
import Foundation
import Observation

@MainActor @Observable
final class KubectlManager {
    enum Source: String, Sendable { case managed, system, custom }

    static let shared = KubectlManager()
    nonisolated static let version = "v1.35.3"
    nonisolated static let managedURL = URL.applicationSupportDirectory
        .appendingPathComponent("Termstead/Tools/kubectl")
    nonisolated static let defaultCandidates = [
        "/opt/homebrew/bin/kubectl", "/usr/local/bin/kubectl", "/opt/local/bin/kubectl",
        "/Applications/Docker.app/Contents/Resources/bin/kubectl", "/usr/bin/kubectl"
    ]

    // Keep the release and both official SHA-256 values together. Never trust a
    // checksum fetched over the same connection as the executable.
    private nonisolated static let release: (arch: String, digest: String) = {
        var arm: Int32 = 0
        var size = MemoryLayout.size(ofValue: arm)
        // Prefer the native tool on Apple silicon even when running under Rosetta.
        if sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0, arm == 1 {
            return ("arm64", "280651239d84bab214ba83403666bf6976a5fa0dbdb41404f26eb6f276d34963")
        }
        return ("amd64", "2f339b1eae2e1792ec08da281b37afbeee94f70bed6b7398e7efd81ba08f8d37")
    }()

    private enum Failure: String, LocalizedError {
        case invalid = "Choose a working kubectl executable that supports client version checks."
        case missing = "Download the managed copy before switching to it."
        case integrity = "The managed kubectl does not match the approved release. Update or reinstall it."
        case download = "Could not download kubectl from dl.k8s.io. Check your connection and try again."
        case install = "Could not install kubectl in Application Support. Check permissions and free space."
        case remove = "Could not remove the managed kubectl. Check permissions and try again."

        var errorDescription: String? { rawValue }
    }

    private static let key = "kubectl.selection"
    private let defaults: UserDefaults
    private let managedFile: URL
    private let candidates: [String]
    private(set) var source: Source
    private(set) var path: String
    struct Installation: Identifiable, Equatable, Sendable {
        let path: String
        let name: String
        var id: String { path }
    }

    private(set) var installations: [Installation] = []
    private(set) var installedVersion: String?
    private(set) var managedInstalled = false
    private(set) var updateAvailable = false
    private(set) var busy = false
    private(set) var progress: Double?
    private(set) var error: String?
    var downloading: Bool { progress != nil }
    var ready: Bool { installedVersion != nil }
    @ObservationIgnored private var download: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, managedFile: URL = KubectlManager.managedURL,
         candidates: [String] = KubectlManager.defaultCandidates) {
        self.defaults = defaults
        self.managedFile = managedFile
        self.candidates = candidates
        let saved = defaults.dictionary(forKey: Self.key) as? [String: String]
        if let saved, let kind = Source(rawValue: saved["source"] ?? ""), kind != .managed,
           let file = saved["path"], Self.validPath(file), kind != .system || candidates.contains(file) {
            source = kind
            path = file
        } else {
            source = .managed
            path = managedFile.path
        }
    }

    func refresh() { check(source, path: path) }
    func checkForUpdates() { refresh() }
    func useManaged() { check(.managed, path: managedFile.path) }
    func useCustom(_ path: String) { check(.custom, path: path) }
    func useSystem(_ path: String) {
        guard candidates.contains(path) else { return }
        check(.system, path: path)
    }

    private func select(_ kind: Source, path: String, version: String) {
        defaults.set(["source": kind.rawValue, "path": path], forKey: Self.key)
        source = kind
        self.path = path
        installedVersion = version
    }

    // Only the explicitly selected tool may be launched. Looking for a system
    // installation must never execute a candidate, even to fetch its version.
    private func check(_ kind: Source, path: String) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            let (detected, exists, matches) = await BlockingWork.wait { [candidates, managedFile] in
                let paths = Self.discover(candidates, preferred: path)
                let exists = FileManager.default.fileExists(atPath: managedFile.path)
                let matches = exists && Self.isExecutable(managedFile.path) && (try? Self.verify(managedFile, sha256: Self.release.digest)) != nil
                return (paths, exists, matches)
            }
            installations = detected
            managedInstalled = exists
            updateAvailable = exists && !matches
            do {
                if kind == .managed && !matches {
                    if !exists && source == .managed { installedVersion = nil; return }
                    throw exists ? Failure.integrity : Failure.missing
                }
                let version = try await BlockingWork.run {
                    guard Self.validPath(path) else { throw Failure.invalid }
                    return try Self.probe(URL(fileURLWithPath: path))
                }
                select(kind, path: path, version: version)
            } catch {
                if source == kind && self.path == path { installedVersion = nil }
                self.error = (error as? Failure ?? .invalid).localizedDescription
            }
        }
    }

    struct Selection: Sendable {
        let file: URL
        let managed: Bool

        // Keep a private APFS clone for open sessions, including reconnecting shells.
        // Replacing or removing the managed tool must not change what they run.
        func prepare(at destination: URL) throws {
            do {
                if managed {
                    var info = stat()
                    guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                          info.st_size <= KubectlDownload.limit else { throw Failure.integrity }
                    try FileManager.default.copyItem(at: file, to: destination)
                    try KubectlManager.verify(destination, sha256: KubectlManager.release.digest)
                }
                _ = try KubectlManager.probe(destination)
            } catch {
                throw KubernetesError.unavailable
            }
        }
    }

    var selection: Selection {
        Selection(file: URL(fileURLWithPath: path), managed: source == .managed)
    }

    func install() {
        guard !busy else { return }
        busy = true
        progress = 0
        error = nil
        download = Task {
            defer { progress = nil; busy = false; download = nil }
            let directory = managedFile.deletingLastPathComponent()
            let staged = directory.appendingPathComponent(".kubectl-\(UUID().uuidString)")
            do {
                try await BlockingWork.run {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    var info = stat()
                    guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                          info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw Failure.install }
                }
                let url = URL(string: "https://dl.k8s.io/release/\(Self.version)/bin/darwin/\(Self.release.arch)/kubectl")!
                try Task.checkCancellation()
                let transfer = KubectlDownload(destination: staged)
                let session = transfer.session()
                defer { session.invalidateAndCancel() }
                session.downloadTask(with: url).resume()
                for try await value in transfer.updates { progress = value }
                try Task.checkCancellation()
                let version = try await BlockingWork.run {
                    try Self.verify(staged, sha256: Self.release.digest)
                    guard chmod(staged.path, 0o700) == 0 else { throw Failure.install }
                    return try Self.probe(staged)
                }
                try Task.checkCancellation()
                // Commit only a verified, runnable binary. Never delete the old
                // copy first, including on an interrupted or failed update.
                progress = nil
                try await BlockingWork.run { [managedFile] in
                    guard rename(staged.path, managedFile.path) == 0 else { throw Failure.install }
                }
                managedInstalled = true
                updateAvailable = false
                select(.managed, path: managedFile.path, version: version)
            } catch {
                await BlockingWork.wait { _ = unlink(staged.path) }
                if !Task.isCancelled { self.error = (error as? Failure ?? .install).localizedDescription }
            }
        }
    }

    func cancel() {
        if downloading { download?.cancel() }
    }

    func remove() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            let removed = await BlockingWork.wait { [managedFile] in
                // A symlink in place of Tools must not redirect deletion to a
                // different installation, such as a package manager's bin folder.
                let directory = managedFile.deletingLastPathComponent()
                let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else { return errno == ENOENT }
                defer { close(fd) }
                return unlinkat(fd, managedFile.lastPathComponent, 0) == 0 || errno == ENOENT
            }
            guard removed else { error = Failure.remove.localizedDescription; return }
            managedInstalled = false
            updateAvailable = false
            if source == .managed { installedVersion = nil }
        }
    }

    // Keep the user's selected alias when present. Otherwise prefer the direct
    // path over a symlink, without reordering distinct installations.
    nonisolated static func discover(_ paths: [String], preferred: String) -> [Installation] {
        var order: [String] = []
        var choices: [String: String] = [:]
        for path in paths where isExecutable(path) {
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if choices[target] == nil { order.append(target) }
            if choices[target] == nil || path == preferred || (path == target && choices[target] != preferred) {
                choices[target] = path
            }
        }
        let found = order.compactMap { target -> Installation? in
            guard let path = choices[target] else { return nil }
            let name: String
            if target == "/Applications/Docker.app/Contents/Resources/bin/kubectl" {
                name = "Docker Desktop"
            } else if target.hasPrefix("/opt/homebrew/") || target.hasPrefix("/usr/local/Cellar/") {
                name = "Homebrew"
            } else if target.hasPrefix("/opt/local/") {
                name = "MacPorts"
            } else {
                name = "System"
            }
            return Installation(path: path, name: name)
        }
        return found.map { item in
            guard found.contains(where: { $0.name == item.name && $0.path != item.path }) else { return item }
            let folder = URL(fileURLWithPath: item.path).deletingLastPathComponent().path
            return Installation(path: item.path, name: item.name + " · " + folder)
        }
    }

    private nonisolated static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.utf8.contains(0)
    }

    private nonisolated static func isExecutable(_ path: String) -> Bool {
        var info = stat()
        return validPath(path) && stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            && FileManager.default.isExecutableFile(atPath: path)
    }

    nonisolated static func verify(_ file: URL, sha256: String) throws {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.integrity }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= KubectlDownload.limit else { throw Failure.integrity }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty { digest.update(data: chunk) }
        guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw Failure.integrity
        }
    }

    nonisolated static func probe(_ file: URL) throws -> String {
        guard isExecutable(file.path) else { throw Failure.invalid }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = file
        process.arguments = ["version", "--client", "--output=json"]
        process.environment = ["HOME": "/var/empty", "KUBECONFIG": "/dev/null", "KUBECTL_KUBERC": "false",
                               "KUBERC": "off", "PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.invalid }
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        // A selected executable can hang or leave a child holding stdout open.
        let deadline = ContinuousClock.now + .seconds(5)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            guard ContinuousClock.now < deadline, data.count <= 64 * 1024 else { throw Failure.invalid }
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer.prefix(count)); continue }
            if count < 0 && errno != EAGAIN && errno != EINTR { throw Failure.invalid }
            if !process.isRunning && count == 0 { break }
            usleep(10_000)
        }
        guard process.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let client = json["clientVersion"] as? [String: Any], let version = client["gitVersion"] as? String,
              version.range(of: #"\Av[0-9]+\.[0-9]+\.[0-9]+[-+.A-Za-z0-9]*\z"#, options: .regularExpression) != nil
        else { throw Failure.invalid }
        return version
    }

    private final class KubectlDownload: NSObject, URLSessionDownloadDelegate {
        static let limit: Int64 = 128 * 1024 * 1024
        let destination: URL
        let (updates, continuation) = AsyncThrowingStream<Double, any Error>.makeStream(bufferingPolicy: .bufferingNewest(1))

        init(destination: URL) { self.destination = destination }

        func session() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForResource = 300
            return URLSession(configuration: config, delegate: self, delegateQueue: nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesWritten <= Self.limit, totalBytesExpectedToWrite <= Self.limit else {
                downloadTask.cancel()
                return
            }
            if totalBytesExpectedToWrite > 0 {
                continuation.yield(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
                  response.url?.scheme == "https" else {
                continuation.finish(throwing: Failure.download)
                return
            }
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                // Cancellation can finish the stream and clean the staging path
                // while this callback is still moving the file.
                if case .terminated = continuation.yield(1) { _ = unlink(destination.path) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: Failure.install)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if error != nil { continuation.finish(throwing: Failure.download) }
        }
    }
}
