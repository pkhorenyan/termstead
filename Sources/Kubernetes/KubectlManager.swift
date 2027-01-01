import Foundation
import Observation

@MainActor @Observable
final class KubectlManager {
    enum Source: String, Sendable { case system, custom }

    static let shared = KubectlManager()
    nonisolated static let defaultCandidates = [
        "/opt/homebrew/bin/kubectl", "/usr/local/bin/kubectl", "/opt/local/bin/kubectl",
        "/Applications/Docker.app/Contents/Resources/bin/kubectl", "/usr/bin/kubectl"
    ]

    private enum Failure: String, LocalizedError {
        case invalid = "Choose a working kubectl executable that supports client version checks."
        var errorDescription: String? { rawValue }
    }

    private static let key = "kubectl.selection"
    private let defaults: UserDefaults
    private let candidates: [String]
    private(set) var source: Source?
    private(set) var path: String?

    struct Installation: Identifiable, Equatable, Sendable {
        let path: String
        let name: String
        var id: String { path }
    }

    private(set) var installations: [Installation] = []
    private(set) var installedVersion: String?
    private(set) var busy = false
    private(set) var error: String?
    var ready: Bool { installedVersion != nil }

    init(defaults: UserDefaults = .standard, candidates: [String] = KubectlManager.defaultCandidates) {
        self.defaults = defaults
        self.candidates = candidates
        let saved = defaults.dictionary(forKey: Self.key) as? [String: String]
        if let saved, let kind = Source(rawValue: saved["source"] ?? ""),
           let file = saved["path"], Self.validPath(file), kind != .system || candidates.contains(file) {
            source = kind
            path = file
        }
    }

    func refresh() { check(source, path: path) }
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
    private func check(_ kind: Source?, path: String?) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            installations = await BlockingWork.wait { [candidates] in
                Self.discover(candidates, preferred: path)
            }
            guard let kind, let path else { return }
            do {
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

    // Keep the user's selected alias when present. Otherwise prefer the direct
    // path over a symlink, without reordering distinct installations.
    nonisolated static func discover(_ paths: [String], preferred: String?) -> [Installation] {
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
}
