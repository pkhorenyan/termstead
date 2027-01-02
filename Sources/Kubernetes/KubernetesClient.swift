import Foundation
import os

struct KubernetesContext: Identifiable, Hashable, Sendable {
    let name: String
    let cluster: String
    let namespace: String
    let server: String
    var id: String { name }
}

enum KubernetesError: String, LocalizedError {
    case invalidYAML = "Invalid YAML. Check indentation and use a single resource."
    case manifestIdentity = "Keep the original kind, API version, name, namespace, UID and resource version."
    case logOverflow = "Live logs stopped because the stream exceeded the buffer. Refresh to see the latest lines."
    case unavailable = "Kubernetes requires kubectl on this Mac. Choose a local executable in Settings → Kubernetes."
    case invalidConfig = "Invalid kubeconfig. Check the clusters, users and contexts."
    case insecureServer = "Use an HTTPS API server. Plain HTTP is allowed only on localhost."
    case externalFiles = "Use a self-contained kubeconfig with embedded certificates, keys and tokens."
    case plugins = "Kubeconfig authentication plugins are not supported. Use an embedded credential."
    case invalidTarget = "Invalid Kubernetes context, namespace, resource or container."
    case invalidPort = "Choose a pod or service and ports between 1 and 65535."
    case requestFailed = "Kubernetes request failed. Check the connection, certificates and access permissions."
    case containerWaiting = "The container has not started yet. Check pod events for the reason."
    case podUnscheduled = "The pod is waiting for a node. Check scheduling events before retrying."
    case logsUnavailable = "The node cannot provide this container’s logs. Check pod events and log retention."
    case containerUnavailable = "The container is no longer available. Refresh the pod and select a container."
    case serverUnavailable = "The Kubernetes API or node is temporarily unavailable. Try again."
    case noPreviousLogs = "There is no previous container run to show."
    case networkUnavailable = "API server unreachable. Check the network and Local Network access for Termstead."
    case connectionRefused = "API server refused the connection. Check the server address and port."
    case connectionTimeout = "API server timed out. Check the connection and try again."
    case certificateError = "API server certificate verification failed. Check the kubeconfig and server certificate."
    case dnsError = "Could not resolve the API server address. Check DNS and VPN."
    case forbidden = "Access denied. The current Kubernetes identity lacks permission for this request."
    case unauthorized = "Kubernetes rejected the credentials. Check that they are valid and have not expired."
    case invalidResponse = "The Kubernetes API returned an invalid response."
    case replacedPod = "This pod has been replaced. Refresh the pod list and select it again."
    case replacedResource = "This resource has been replaced. Refresh the list and select it again."
    case pausedDeployment = "Resume this deployment before restarting it."
    case notFound = "The requested resource was not found. Refresh the list and try again."
    case updateRejected = "The resource changed or the request was rejected. Refresh the resource and try again."
    case disruptionBudget = "Eviction blocked by a PodDisruptionBudget. Check allowed disruptions before retrying."
    case throttled = "Kubernetes is rate limiting requests. Try again later."
    case drainChanged = "The pods on this node changed. Review a new drain plan before continuing."
    case drainTimeout = "Timed out waiting for evicted pods to terminate. Check the node before retrying."
    case tooLarge = "Kubernetes data exceeds the size limit. Try a smaller configuration or namespace."

    var errorDescription: String? { rawValue }

    var isTransientConnectionError: Bool {
        switch self {
        case .networkUnavailable, .connectionTimeout, .connectionRefused, .dnsError, .serverUnavailable:
            return true
        default:
            return false
        }
    }

    static func requestError(_ message: String) -> KubernetesError {
        if message.contains("(Forbidden)") { return .forbidden }
        if message.contains("(Unauthorized)") || message.contains("You must be logged in") { return .unauthorized }
        if message.contains("(NotFound)") { return .notFound }
        if message.localizedCaseInsensitiveContains("disruption budget") ||
            message.localizedCaseInsensitiveContains("PodDisruptionBudget") { return .disruptionBudget }
        if message.contains("(TooManyRequests)") { return .throttled }
        if message.contains("(BadRequest)") && message.contains("waiting to start") { return .containerWaiting }
        if message.contains("(BadRequest)") && message.contains("previous terminated container") { return .noPreviousLogs }
        if message.contains("unable to retrieve container logs") || message.contains("failed to open log file") {
            return .logsUnavailable
        }
        if message.contains("(BadRequest)") && message.contains("is not valid for pod") { return .containerUnavailable }
        if message.contains("(ServiceUnavailable)") || message.contains("(InternalError)") ||
            message.contains("(BadGateway)") || message.contains("(GatewayTimeout)") { return .serverUnavailable }
        if message.contains("(Conflict)") || message.contains("(Invalid)") || message.contains("The request is invalid")
            || message.contains("(AlreadyExists)") || message.contains("(BadRequest)") {
            return .updateRejected
        }
        let detail = message.lowercased()
        if detail.contains("x509:") || detail.contains("failed to verify certificate") { return .certificateError }
        if detail.contains("no such host") { return .dnsError }
        if detail.contains("connection refused") { return .connectionRefused }
        if detail.contains("timeout") || detail.contains("deadline exceeded") || detail.contains("timed out") {
            return .connectionTimeout
        }
        if detail.contains("no route to host") || detail.contains("network is unreachable")
            || detail.contains("operation not permitted") || detail.contains("connection reset by peer")
            || detail.contains("network is down") || detail.contains("unexpected eof") ||
            detail.contains("broken pipe") { return .networkUnavailable }
        return .requestFailed
    }
}

struct KubernetesLogDecoder {
    private var pending = Data()

    mutating func decode(_ chunk: Data) -> String {
        var data = pending
        data.append(chunk)
        // A pipe read can split the last scalar, leaving at most three bytes to carry.
        if let index = data.suffix(3).lastIndex(where: { $0 & 0xC0 != 0x80 }) {
            let length: Int = switch data[index] {
            case 0xC2...0xDF: 2
            case 0xE0...0xEF: 3
            case 0xF0...0xF4: 4
            default: 1
            }
            if data.endIndex - index < length {
                pending = Data(data[index...])
                return String(decoding: data[..<index], as: UTF8.self)
            }
        }
        pending = Data()
        return String(decoding: data, as: UTF8.self)
    }

    mutating func finish() -> String {
        defer { pending = Data() }
        return String(decoding: pending, as: UTF8.self)
    }
}

/// Keep this value alive while the terminal, log stream or port forward uses its private kubeconfig.
struct KubernetesCommand: Sendable {
    fileprivate let workspace: KubernetesWorkspace
    fileprivate let options: [String]
    fileprivate var simulatedShell = false
    fileprivate var target: KubernetesResource?
    fileprivate var targetContext: String?
    fileprivate var shellCheck = false

    func verifyTarget() async throws {
        guard let target, let context = targetContext else { return }
        let path = "/api/v1/namespaces/\(target.namespace)/\(target.kind.rawValue)/\(target.name)"
        let check = KubernetesCommand(workspace: workspace,
                                      options: ["--context=\(context)", "get", "--request-timeout=8s", "--raw=\(path)"],
                                      shellCheck: shellCheck)
        let data = try await check.run(failure: .requestFailed)
        try Task.checkCancellation()
        try target.validateTargetIdentity(data)
    }
    var executable: String { simulatedShell ? "/bin/sh" : workspace.executable }
    var arguments: [String] {
        simulatedShell ? options : ["--kubeconfig=\(workspace.config.path)"] + options
    }

    // Sample input is matched as text only. Never pass it to a local command interpreter.
    fileprivate static let labShell = #"""
    printf 'Simulated container shell · %s/%s · %s\nType help for available commands.\n' "$1" "$2" "$3"
    while printf '%s:/app$ ' "$2" && IFS= read -r line; do
        case "$line" in
            help) printf 'hostname  pwd  whoami  ls  env  echo  clear  exit\n' ;;
            hostname) printf '%s\n' "$2" ;;
            pwd) printf '/app\n' ;;
            whoami) printf 'app\n' ;;
            ls) printf 'config.yaml  logs  server\n' ;;
            env) printf 'NAMESPACE=%s\nHOSTNAME=%s\nCONTAINER=%s\n' "$1" "$2" "$3" ;;
            echo\ *) printf '%s\n' "${line#echo }" ;;
            clear) printf '\033[2J\033[H' ;;
            exit) break ;;
            '') ;;
            *) printf 'Unsupported in the simulator. Type help.\n' ;;
        esac
    done
    """#
    var environment: [String: String] {
        ["HOME": workspace.directory.path, "TMPDIR": workspace.directory.path,
         "KUBECTL_KUBERC": "false", "KUBERC": "off", "PATH": "/usr/bin:/bin",
         "LANG": "en_US.UTF-8", "TERM": "xterm-256color"]
    }

    func openShellTab() -> Bool { workspace.openShellTab() }
    func closeShellTab() { workspace.closeShellTab() }

    func start(_ process: Process) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        try workspace.start(process, shellCheck: shellCheck)
    }

    fileprivate func run(failure: KubernetesError, input: Data? = nil) async throws -> Data {
        try await run(failure: failure, timeout: 30, input: input) { output in
            var data = Data()
            while let chunk = try output.read(upToCount: 65536), !chunk.isEmpty {
                guard data.count + chunk.count <= 32 * 1024 * 1024 else { throw KubernetesError.tooLarge }
                data.append(chunk)
            }
            return data
        }
    }

    fileprivate func streamLogs() -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(64)) { continuation in
            let producer = Task {
                do {
                    try await run(failure: .requestFailed, timeout: nil) { output in
                        var decoder = KubernetesLogDecoder()
                        var bytes = Data(count: 16384)
                        while true {
                            // Deliver short writes immediately, even when the pod goes quiet.
                            let count = bytes.withUnsafeMutableBytes {
                                Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count)
                            }
                            if count < 0 && errno == EINTR { continue }
                            guard count >= 0 else { throw KubernetesError.requestFailed }
                            if count == 0 { break }
                            let text = decoder.decode(bytes.prefix(count))
                            if !text.isEmpty { try Self.enqueueLog(text, into: continuation) }
                        }
                        let tail = decoder.finish()
                        if !tail.isEmpty { try Self.enqueueLog(tail, into: continuation) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error as? KubernetesError ?? .requestFailed)
                }
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    static func enqueueLog(_ text: String, into continuation: AsyncThrowingStream<String, any Error>.Continuation) throws {
        switch continuation.yield(text) {
        case .enqueued: break
        case .dropped: throw KubernetesError.logOverflow
        case .terminated: throw CancellationError()
        @unknown default: throw KubernetesError.requestFailed
        }
    }

    private func run<Result: Sendable>(failure: KubernetesError, timeout: TimeInterval?, input: Data? = nil,
                                       consume: @escaping @Sendable (FileHandle) throws -> Result) async throws -> Result {
        let process = Process()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await BlockingWork.run {
                let output = Pipe(), errors = Pipe()
                let stdin = input.map { _ in Pipe() }
                if let stdin {
                    guard fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                        throw KubernetesError.requestFailed
                    }
                    process.standardInput = stdin
                } else {
                    process.standardInput = FileHandle.nullDevice
                }
                process.standardOutput = output
                process.standardError = failure == .requestFailed ? errors : FileHandle.nullDevice
                try start(process)
                let stop = DispatchWorkItem {
                    if process.isRunning { process.terminate() }
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
                }
                defer {
                    stop.cancel()
                    if process.isRunning {
                        process.terminate()
                        process.waitUntilExit()
                    }
                }
                // Cancellation can arrive before Process.run() makes the child visible.
                if cancelled.withLock({ $0 }) { throw CancellationError() }
                // Drain both streams concurrently. Neither parser errors nor arbitrary
                // server responses are safe to display verbatim.
                let result = OSAllocatedUnfairLock(initialState: failure)
                let group = DispatchGroup()
                if let input, let writer = stdin?.fileHandleForWriting {
                    // A template can exceed pipe capacity. Keep draining output while kubectl reads it.
                    DispatchQueue.global().async(group: group) {
                        defer { try? writer.close() }
                        try? writer.write(contentsOf: input)
                    }
                }
                if failure == .requestFailed {
                    DispatchQueue.global().async(group: group) {
                        var prefix = Data()
                        while let part = try? errors.fileHandleForReading.read(upToCount: 4096), !part.isEmpty {
                            if prefix.count < 4096 { prefix.append(part) }
                        }
                        let error = KubernetesError.requestError(String(decoding: prefix, as: UTF8.self))
                        result.withLock { $0 = error }
                    }
                }
                let data = try consume(output.fileHandleForReading)
                process.waitUntilExit()
                group.wait()
                guard process.terminationStatus == 0 else { throw result.withLock { $0 } }
                return data
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            if process.isRunning { process.terminate() }
        }
    }
}

private final class KubernetesWorkspace: Sendable {
    let executable: String
    private static let prefix = "termstead-kube-"
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
    var config: URL { directory.appendingPathComponent("config") }

    // A shell tab can reconnect after its browser closes. Only those tabs keep
    // the config alive once the browser's requests and forwards have stopped.
    private struct Entry: Sendable {
        let lock: Int32
        var closed = false
        var shellTabs = 0
        var processes = Set<Process>()
        var shellChecks = Set<Process>()
    }

    private struct Registry: Sendable {
        var entries = [URL: Entry]()
        var quitting = false

        mutating func close(_ directory: URL, force: Bool = false) {
            guard var entry = entries[directory] else { return }
            let remove = force || entry.shellTabs == 0
            let stopping = remove ? entry.processes.union(entry.shellChecks) : entry.processes
            for process in stopping where process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            if remove {
                entries.removeValue(forKey: directory)
                try? FileManager.default.removeItem(at: directory)
                Darwin.close(entry.lock)
            } else {
                entry.closed = true
                entry.processes.removeAll()
                entries[directory] = entry
            }
        }
    }

    private static let registry = OSAllocatedUnfairLock(initialState: Registry())

    init(text: String, tool: URL) throws {
        executable = tool.path
        guard text.utf8.count <= KubernetesClient.kubeconfigLimit else { throw KubernetesError.tooLarge }
        // Validate the selected local tool before creating any credential files.
        do { _ = try KubectlManager.probe(tool) }
        catch { throw KubernetesError.unavailable }
        let data = Data(text.utf8)
        try Self.registry.withLock { registry in
            guard !registry.quitting else { throw CancellationError() }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            guard let descriptor = Self.lockDirectory(directory) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard FileManager.default.createFile(atPath: config.path, contents: data,
                                                 attributes: [.posixPermissions: 0o600]) else {
                try? FileManager.default.removeItem(at: directory)
                Darwin.close(descriptor)
                throw CocoaError(.fileWriteUnknown)
            }
            registry.entries[directory] = Entry(lock: descriptor)
        }
    }

    deinit {
        Self.registry.withLock { $0.close(directory, force: true) }
    }

    func start(_ process: Process, shellCheck: Bool) throws {
        let onExit = process.terminationHandler
        process.terminationHandler = { [weak self] child in
            self?.finished(child)
            onExit?(child)
        }
        // Serialize spawn with close so no child can appear after the exit sweep.
        try Self.registry.withLock { registry in
            guard let entry = registry.entries[directory],
                  !entry.closed || (shellCheck && entry.shellTabs > 0) else { throw CancellationError() }
            try process.run()
            if shellCheck {
                registry.entries[directory]?.shellChecks.insert(process)
            } else {
                registry.entries[directory]?.processes.insert(process)
            }
        }
    }

    private func finished(_ process: Process) {
        Self.registry.withLock { registry in
            _ = registry.entries[directory]?.processes.remove(process)
            _ = registry.entries[directory]?.shellChecks.remove(process)
        }
    }

    func openShellTab() -> Bool {
        Self.registry.withLock { registry in
            guard registry.entries[directory]?.closed == false else { return false }
            registry.entries[directory]?.shellTabs += 1
            return true
        }
    }

    func closeShellTab() {
        Self.registry.withLock { registry in
            registry.entries[directory]?.shellTabs -= 1
            if let entry = registry.entries[directory], entry.closed && entry.shellTabs == 0 {
                registry.close(directory)
            }
        }
    }

    func close() { Self.registry.withLock { $0.close(directory) } }

    static func shutdown() {
        registry.withLock { registry in
            registry.quitting = true
            for directory in registry.entries.keys { registry.close(directory, force: true) }
        }
    }

    // The kernel releases this lock after a crash. Never follow a symlink or remove
    // a directory belonging to another running copy of Termstead.
    private static func lockDirectory(_ url: URL) -> Int32? {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    static func cleanOrphans(in parent: URL) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  let fd = lockDirectory(entry) else { continue }
            defer { Darwin.close(fd) }
            try? manager.removeItem(at: entry)
        }
    }
}

final class KubernetesClient: Sendable {
    static let kubeconfigLimit = 8 * 1024 * 1024
    private let workspace: KubernetesWorkspace
    private let isLab: Bool
    let contexts: [KubernetesContext]
    let currentContext: String

    private init(workspace: KubernetesWorkspace, contexts: [KubernetesContext], currentContext: String, isLab: Bool) {
        self.isLab = isLab
        self.workspace = workspace
        self.contexts = contexts
        self.currentContext = currentContext
    }

    static func cleanOrphanedWorkspaces(in parent: URL = FileManager.default.temporaryDirectory) {
        KubernetesWorkspace.cleanOrphans(in: parent)
    }

    func close() { workspace.close() }

    static func shutdown() { KubernetesWorkspace.shutdown() }

    static func open(config: String, isLab: Bool = false, executable: URL? = nil) async throws -> KubernetesClient {
        let tool: URL
        if let executable { tool = executable }
        else if let path = await KubectlManager.shared.path { tool = URL(fileURLWithPath: path) }
        else { throw KubernetesError.unavailable }
        try Task.checkCancellation()
        let workspace = try await BlockingWork.run { try KubernetesWorkspace(text: config, tool: tool) }
        // Never flatten before validation. That would dereference local files from untrusted input.
        let command = KubernetesCommand(workspace: workspace, options: ["config", "view", "--raw", "-o=json"])
        let data = try await command.run(failure: .invalidConfig)
        let parsed = try parseConfiguration(data)
        // Every subsequent invocation sees exactly the document we checked, without merging ~/.kube.
        try await BlockingWork.run {
            let handle = try FileHandle(forWritingTo: workspace.config)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: data)
        }
        return KubernetesClient(workspace: workspace, contexts: parsed.contexts,
                                currentContext: parsed.currentContext, isLab: isLab)
    }

    static func parseConfiguration(_ data: Data) throws -> (contexts: [KubernetesContext], currentContext: String) {
        typealias Object = [String: Any]
        guard let config = try? JSONSerialization.jsonObject(with: data) as? Object,
              let clusters = config["clusters"] as? [Object],
              let entries = config["contexts"] as? [Object], !entries.isEmpty else { throw KubernetesError.invalidConfig }
        var servers: [String: String] = [:]
        for entry in clusters {
            guard let name = entry["name"] as? String, !name.isEmpty,
                  let cluster = entry["cluster"] as? Object,
                  let server = cluster["server"] as? String,
                  let url = URLComponents(string: server), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.query == nil,
                  url.fragment == nil else { throw KubernetesError.invalidConfig }
            let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
            guard url.scheme == "https" || (url.scheme == "http" && loopback) else { throw KubernetesError.insecureServer }
            guard cluster["certificate-authority"] == nil else { throw KubernetesError.externalFiles }
            servers[name] = server
        }
        var users: Set<String> = []
        for entry in config["users"] as? [Object] ?? [] {
            guard let name = entry["name"] as? String, let user = entry["user"] as? Object else {
                throw KubernetesError.invalidConfig
            }
            guard user["exec"] == nil, user["auth-provider"] == nil else { throw KubernetesError.plugins }
            guard user["tokenFile"] == nil, user["client-key"] == nil, user["client-certificate"] == nil else {
                throw KubernetesError.externalFiles
            }
            users.insert(name)
        }
        let contexts = try entries.map { entry -> KubernetesContext in
            guard let name = entry["name"] as? String, !name.isEmpty,
                  name.rangeOfCharacter(from: .controlCharacters) == nil,
                  let context = entry["context"] as? Object, let cluster = context["cluster"] as? String,
                  let server = servers[cluster] else { throw KubernetesError.invalidConfig }
            let user = context["user"] as? String ?? ""
            let configured = context["namespace"] as? String ?? ""
            let namespace = configured.isEmpty ? "default" : configured
            guard (user.isEmpty || users.contains(user)), validName(namespace) else { throw KubernetesError.invalidConfig }
            return KubernetesContext(name: name, cluster: cluster, namespace: namespace, server: server)
        }
        let selected = config["current-context"] as? String
        let current = contexts.first { $0.name == selected } ?? contexts[0]
        return (contexts, current.name)
    }

    static func validName(_ value: String) -> Bool {
        value.range(of: #"\A[a-z0-9](?:[-a-z0-9.]*[a-z0-9])?\z"#, options: .regularExpression) != nil
    }

    private func command(_ options: [String], context: String) throws -> KubernetesCommand {
        guard contexts.contains(where: { $0.name == context }) else { throw KubernetesError.invalidTarget }
        return KubernetesCommand(workspace: workspace, options: ["--context=\(context)"] + options)
    }

    private func get(_ path: String, context: String, timeout: Int = 20) async throws -> Data {
        let request = try command(["get", "--request-timeout=\(timeout)s", "--raw=\(path)"], context: context)
        return try await request.run(failure: .requestFailed)
    }

    private func list(_ path: String, context: String, timeout: Int = 20) async throws -> Data {
        try await Self.listData(path) { try await get($0, context: context, timeout: timeout) }
    }

    static func listData(_ path: String, byteLimit: Int = 128 * 1024 * 1024,
                         fetch: (String) async throws -> Data) async throws -> Data {
        typealias Object = [String: Any]
        // Some Metrics API implementations don't support a limit. Still follow a token if provided.
        let base = path.hasPrefix("/apis/metrics.k8s.io/") ? path : path + (path.contains("?") ? "&" : "?") + "limit=250"
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var request = base
        var seen = Set<String>()
        var remaining = byteLimit
        var result = Data(#"{"items":["#.utf8)
        var hasItems = false
        for page in 0..<256 {
            try Task.checkCancellation()
            let data = try await fetch(request)
            try Task.checkCancellation()
            guard data.count <= remaining else { throw KubernetesError.tooLarge }
            remaining -= data.count
            guard let list = try? JSONSerialization.jsonObject(with: data) as? Object,
                  let items = list["items"] as? [Object],
                  let metadata = (list["metadata"] ?? Object()) as? Object,
                  let token = (metadata["continue"] ?? "") as? String else { throw KubernetesError.invalidResponse }
            if page == 0, token.isEmpty { return data }

            // Keep only one decoded page in memory while joining the item arrays.
            if !items.isEmpty {
                let array = try JSONSerialization.data(withJSONObject: items, options: .withoutEscapingSlashes)
                if hasItems { result.append(0x2C) }
                guard result.count + array.count <= byteLimit else { throw KubernetesError.tooLarge }
                result.append(array.dropFirst().dropLast())
                hasItems = true
            }
            if token.isEmpty {
                result.append(contentsOf: "]}".utf8)
                return result
            }
            guard token.utf8.count <= 8192, seen.insert(token).inserted,
                  let encoded = token.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                throw KubernetesError.invalidResponse
            }
            request = base + (base.contains("?") ? "&" : "?") + "continue=" + encoded
        }
        throw KubernetesError.tooLarge
    }

    func namespaces(context: String) async throws -> [String] {
        // macOS may still be granting local network access during the first request.
        let data: Data
        do {
            data = try await list("/api/v1/namespaces", context: context)
        } catch let error as KubernetesError where error.isTransientConnectionError || error == .requestFailed {
            try await Task.sleep(for: .seconds(1))
            data = try await list("/api/v1/namespaces", context: context)
        }
        let namespaces = try KubernetesResource.items(data).compactMap { item in
            (item["metadata"] as? [String: Any])?["name"] as? String
        }
        return namespaces.filter(Self.validName).sorted()
    }

    private func nodeMetrics(context: String) async -> Result<Data, KubernetesError> {
        do {
            return .success(try await list("/apis/metrics.k8s.io/v1beta1/nodes", context: context, timeout: 5))
        } catch {
            return .failure(error as? KubernetesError ?? .requestFailed)
        }
    }

    func dashboard(context: String) async -> KubernetesDashboard {
        async let metrics = nodeMetrics(context: context)
        var lists: [KubernetesKind: Data] = [:]
        var workloads: [KubernetesKind: Int] = [:]
        // Each request starts a kubectl process. Bound the fan-out while keeping RBAC failures independent.
        let connectionError = await withTaskGroup(of: (KubernetesKind, Result<Data, KubernetesError>).self) { group -> KubernetesError? in
            var requests = ([.nodes, .pods, .events] + KubernetesDashboard.workloadKinds).makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let kind = requests.next() else { return }
                group.addTask {
                    let filter = kind == .events ? "?fieldSelector=type%3DWarning" : ""
                    do {
                        let data = try await self.list("\(kind.api)/\(kind.rawValue)\(filter)", context: context, timeout: 5)
                        return (kind, .success(data))
                    } catch {
                        return (kind, .failure(error as? KubernetesError ?? .requestFailed))
                    }
                }
            }
            // Check the first wave before scheduling more requests to an unreachable server.
            for _ in 0..<3 { enqueue() }
            var initialErrors: [KubernetesError] = []
            var completed = 0
            while let (kind, result) = await group.next() {
                completed += 1
                if completed <= 3 {
                    if case .failure(let error) = result { initialErrors.append(error) }
                    if completed == 3 {
                        if let error = initialErrors.first, initialErrors.count == 3,
                           initialErrors.allSatisfy({ $0 == error }),
                           [.connectionTimeout, .connectionRefused, .networkUnavailable, .dnsError,
                            .certificateError, .unauthorized].contains(error) {
                            return error
                        }
                        for _ in 0..<3 { enqueue() }
                    }
                } else {
                    enqueue()
                }
                guard case .success(let result) = result else { continue }
                if KubernetesDashboard.workloadKinds.contains(kind) {
                    workloads[kind] = try? KubernetesResource.items(result).count
                } else {
                    lists[kind] = result
                }
            }
            return nil
        }
        let samples = await metrics
        let metricsError: KubernetesError?
        if case .failure(let error) = samples { metricsError = error }
        else { metricsError = nil }
        return KubernetesDashboard(nodes: lists[.nodes], metrics: try? samples.get(), pods: lists[.pods],
                                   events: lists[.events], workloads: workloads, connectionError: connectionError,
                                   metricsError: metricsError)
    }

    func watchPods(context: String, namespace: String?) throws -> AsyncThrowingStream<String, any Error> {
        if let namespace, !Self.validName(namespace) { throw KubernetesError.invalidTarget }
        let scope = namespace.map { "/namespaces/\($0)" } ?? ""
        let path = "/api/v1\(scope)/pods?watch=true&resourceVersion=0"
        return try command(["get", "--raw=\(path)"], context: context).streamLogs()
    }

    func resources(_ kind: KubernetesKind, context: String, namespace: String?) async throws -> [KubernetesResource] {
        var path = ""
        if let namespace, kind.namespaced {
            guard Self.validName(namespace) else { throw KubernetesError.invalidTarget }
            path += "/namespaces/\(namespace)"
        }
        let endpoint = "\(path)/\(kind.rawValue)"
        if kind == .pods || kind == .nodes {
            async let metrics = try? list("/apis/metrics.k8s.io/v1beta1\(endpoint)", context: context, timeout: 5)
            if kind == .nodes {
                let data = try await list(kind.api + endpoint, context: context)
                return try await KubernetesResource.parseList(data, kind: kind, metrics: metrics)
            }
            async let events = try? list("/api/v1\(path)/events?fieldSelector=type%3DWarning", context: context, timeout: 5)
            let data = try await list(kind.api + endpoint, context: context)
            return try await KubernetesResource.parseList(data, kind: kind, metrics: metrics, events: events)
        }
        let data = try await list(kind.api + endpoint, context: context)
        return try KubernetesResource.parseList(data, kind: kind)
    }

    func relatedResources(_ resource: KubernetesResource, context: String,
                          kind: KubernetesKind) async throws -> [KubernetesResource] {
        try validate(resource, container: nil)
        return try await resource.relatedResources(kind: kind) { target, namespace in
            try await resources(target, context: context, namespace: namespace)
        }
    }

    func endpoints(service: KubernetesResource, context: String) async throws -> [KubernetesResource.Endpoint] {
        guard service.kind == .services else { throw KubernetesError.invalidTarget }
        try validate(service, container: nil)
        let path = "/apis/discovery.k8s.io/v1/namespaces/\(service.namespace)/endpointslices"
        let selector = "?labelSelector=kubernetes.io%2Fservice-name%3D\(service.name)"
        let data = try await list(path + selector, context: context)
        try Task.checkCancellation()
        return try service.endpoints(from: data)
    }

    func deletePod(_ pod: KubernetesResource, context: String) async throws {
        try validate(pod, container: nil)
        let path = "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)"
        let request = try command(["delete", "--raw=\(path)", "-f", "-", "--request-timeout=20s"], context: context)
        _ = try await request.run(failure: .requestFailed, input: pod.podDeletionOptions())
    }

    private func nodePods(_ node: KubernetesResource, context: String) async throws -> Data {
        guard node.kind == .nodes else { throw KubernetesError.invalidTarget }
        try validate(node, container: nil)
        return try await list("/api/v1/pods?fieldSelector=spec.nodeName%3D\(node.name)", context: context)
    }

    func nodeDiagnosticsData(_ node: KubernetesResource, context: String) async -> (pods: Data?, events: Data?) {
        guard node.kind == .nodes, Self.validName(node.name), Self.validName(node.id) else { return (nil, nil) }
        async let pods = try? nodePods(node, context: context)
        async let events = try? list("/api/v1/events?fieldSelector=involvedObject.uid%3D\(node.id)",
                                     context: context, timeout: 5)
        return await (pods, events)
    }

    func setCordoned(_ node: KubernetesResource, context: String, cordoned: Bool) async throws -> KubernetesResource {
        let data = try await patch(node, context: context, input: node.cordonPatch(cordoned))
        return try node.nodeResponse(data, cordoned: cordoned)
    }

    private func drainCandidates(_ node: KubernetesResource, context: String) async throws -> KubernetesDrainPlan {
        guard node.canManageNode else { throw KubernetesError.invalidTarget }
        let pods = try await nodePods(node, context: context)
        try Task.checkCancellation()
        return try KubernetesDrainPlan(node: node, pods: pods, context: context)
    }

    private func evict(_ target: KubernetesDrainPlan.Target, context: String, dryRun: Bool) async throws {
        let endpoint = "/api/v1/namespaces/\(target.namespace)/pods/\(target.name)/eviction" + (dryRun ? "?dryRun=All" : "")
        let request = try command(["create", "--raw=\(endpoint)", "-f", "-", "--request-timeout=20s"], context: context)
        let data = try await request.run(failure: .requestFailed, input: target.evictionRequest(dryRun: dryRun))
        guard let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              status["kind"] as? String == "Status", status["status"] as? String == "Success" else {
            throw KubernetesError.invalidResponse
        }
    }

    func drainPlan(_ node: KubernetesResource, context: String) async throws -> KubernetesDrainPlan {
        var plan = try await drainCandidates(node, context: context)
        // Ask the eviction API about disruption budgets and admission without reserving any disruptions.
        // Limit concurrent kubectl processes even for densely populated nodes.
        try await withThrowingTaskGroup(of: KubernetesDrainPlan.Target?.self) { group in
            var targets = plan.targets.makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let target = targets.next() else { return }
                group.addTask {
                    do {
                        try await self.evict(target, context: context, dryRun: true)
                        return nil
                    } catch KubernetesError.disruptionBudget {
                        return target
                    }
                }
            }
            for _ in 0..<3 { enqueue() }
            while let result = try await group.next() {
                if let blocked = result { plan.block(blocked, error: .disruptionBudget) }
                enqueue()
            }
        }
        try Task.checkCancellation()
        return plan
    }

    func drain(_ plan: KubernetesDrainPlan, context: String,
               progress: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> KubernetesResource {
        guard plan.context == context, plan.canDrain else { throw KubernetesError.invalidTarget }
        let node = plan.node
        let path = try manifestPath(node)
        func checkCordoned() async throws -> KubernetesResource {
            let data = try await get(path, context: context)
            return try node.nodeResponse(data, cordoned: true)
        }

        if node.unschedulable {
            _ = try await checkCordoned()
        } else {
            _ = try await setCordoned(node, context: context, cordoned: true)
        }
        await progress("Cordoned \(node.name)")
        // A pod could have landed here between opening the confirmation and the cordon.
        let fresh = try await drainPlan(node, context: context)
        if let blocker = fresh.blockers.first { await progress(blocker) }
        guard fresh.canDrain, fresh.targets == plan.targets else { throw KubernetesError.drainChanged }
        for target in plan.targets {
            try Task.checkCancellation()
            await progress("Evicting \(target.label)")
            _ = try await checkCordoned()
            try await evict(target, context: context, dryRun: false)
            await progress("Eviction accepted for \(target.label)")
        }

        // Eviction acceptance is asynchronous. Wait for disappearance without issuing a force delete.
        let deadline = ContinuousClock.now + .seconds(120)
        var pending = plan.targets
        while true {
            let remaining = try await drainCandidates(node, context: context)
            let active = Set(remaining.targets.map(\.uid))
            guard remaining.canDrain, active.isSubset(of: pending.map(\.uid)) else {
                throw KubernetesError.drainChanged
            }
            let waiting = active.union(remaining.terminating)
            for target in pending where !waiting.contains(target.uid) {
                await progress("Completed \(target.label)")
            }
            pending.removeAll { !waiting.contains($0.uid) }
            if waiting.isEmpty { break }
            guard ContinuousClock.now < deadline else { throw KubernetesError.drainTimeout }
            try await Task.sleep(for: .seconds(2))
        }
        let result = try await checkCordoned()
        await progress("Drain complete · \(result.name)")
        return result
    }

    func rollbackComparison(_ deployment: KubernetesResource, context: String, to replicaSet: KubernetesResource)
        async throws -> (current: String, target: String) {
        guard deployment.canRollback(to: replicaSet) else { throw KubernetesError.invalidTarget }
        async let current = workloadData(deployment, context: context)
        async let source = workloadData(replicaSet, context: context)
        return try await deployment.rollbackComparison(current: current, to: replicaSet, source: source)
    }

    func rollback(_ deployment: KubernetesResource, context: String,
                  to replicaSet: KubernetesResource) async throws -> KubernetesResource {
        guard deployment.canRollback(to: replicaSet) else { throw KubernetesError.invalidTarget }
        let source = try await workloadData(replicaSet, context: context)
        let input = try deployment.rollbackPatch(to: replicaSet, source: source)
        let data = try await patch(deployment, context: context, input: input)
        return try deployment.workloadResponse(data)
    }

    func updateWorkload(_ resource: KubernetesResource, context: String,
                        action: WorkloadAction) async throws -> KubernetesResource {
        try validate(resource, container: nil)
        if action == .run || action == .retry {
            guard resource.workloadActions.contains(action) else { throw KubernetesError.invalidTarget }
            let source = try await workloadData(resource, context: context)
            let job = try resource.jobRequest(action, source: source)
            let path = "/apis/batch/v1/namespaces/\(resource.namespace)/jobs"
            let request = try command(["create", "--raw=\(path)", "-f", "-", "--request-timeout=20s"], context: context)
            let data = try await request.run(failure: .requestFailed, input: job.data)
            try Task.checkCancellation()
            return try resource.createdJob(data, expectedName: job.name)
        }
        let input = try resource.workloadPatch(action)
        let data = try await patch(resource, context: context, input: Data(input.utf8))
        return try resource.workloadResponse(data)
    }

    private func patch(_ resource: KubernetesResource, context: String, input: Data) async throws -> Data {
        try validate(resource, container: nil)
        let group = resource.kind == .jobs || resource.kind == .cronJobs ? "batch" : "apps"
        let kind = resource.kind == .nodes ? "nodes" : "\(resource.kind.rawValue).\(group)"
        var args = ["patch", kind, resource.name, "--type=json", "--patch-file=/dev/stdin", "--request-timeout=20s", "-o=json"]
        if resource.kind.namespaced { args.append("--namespace=\(resource.namespace)") }
        let request = try command(args, context: context)
        let data = try await request.run(failure: .requestFailed, input: input)
        try Task.checkCancellation()
        return data
    }

    func workload(_ resource: KubernetesResource, context: String) async throws -> KubernetesResource {
        let data = try await workloadData(resource, context: context)
        return try resource.workloadResponse(data)
    }

    private func workloadData(_ resource: KubernetesResource, context: String) async throws -> Data {
        guard resource.kind.isController else { throw KubernetesError.invalidTarget }
        try validate(resource, container: nil)
        let path = "\(resource.kind.api)/namespaces/\(resource.namespace)/\(resource.kind.rawValue)/\(resource.name)"
        let data = try await get(path, context: context, timeout: 10)
        try Task.checkCancellation()
        return data
    }

    static func resourceNameSegment(_ resource: KubernetesResource) throws -> String {
        switch resource.kind {
        case .roles, .roleBindings, .clusterRoles, .clusterRoleBindings:
            // RBAC names are URL path segments, including system names with colons.
            let name = resource.name
            guard !name.isEmpty, name != ".", name != "..",
                  !name.contains("/"), !name.contains("%"),
                  name.rangeOfCharacter(from: .controlCharacters) == nil,
                  let encoded = name.addingPercentEncoding(withAllowedCharacters: CharacterSet(
                    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
                  )) else { throw KubernetesError.invalidTarget }
            return encoded
        default:
            guard validName(resource.name) else { throw KubernetesError.invalidTarget }
            return resource.name
        }
    }

    @discardableResult
    private func validate(_ resource: KubernetesResource, container: String?, forLogs: Bool = false) throws -> String {
        guard resource.kind.namespaced ? Self.validName(resource.namespace) : resource.namespace.isEmpty else {
            throw KubernetesError.invalidTarget
        }
        let name = try Self.resourceNameSegment(resource)
        let allowed = forLogs ? resource.logContainers : resource.containers
        if let container, !Self.validName(container) || !allowed.contains(container) {
            throw KubernetesError.invalidTarget
        }
        return name
    }

    private func resourcePath(_ resource: KubernetesResource) throws -> String {
        let name = try validate(resource, container: nil)
        let scope = resource.kind.namespaced ? "/namespaces/\(resource.namespace)" : ""
        return "\(resource.kind.api)\(scope)/\(resource.kind.rawValue)/\(name)"
    }

    func secretValues(_ resource: KubernetesResource, context: String) async throws -> [String: String] {
        guard resource.kind == .secrets else { throw KubernetesError.invalidTarget }
        let data = try await get(resourcePath(resource), context: context)
        try Task.checkCancellation()
        return try resource.secretValues(data)
    }

    private func manifestPath(_ resource: KubernetesResource) throws -> String {
        guard resource.kind != .secrets else { throw KubernetesError.invalidTarget }
        return try resourcePath(resource)
    }

    func manifest(_ resource: KubernetesResource, context: String) async throws -> KubernetesResource.Manifest {
        let data = try await get(manifestPath(resource), context: context)
        try Task.checkCancellation()
        return try resource.manifest(data)
    }

    func applyManifest(_ resource: KubernetesResource, context: String, yaml: String,
                       version: String) async throws -> KubernetesResource.Manifest {
        guard yaml.utf8.count <= 8 * 1024 * 1024 else { throw KubernetesError.tooLarge }
        let path = try manifestPath(resource)
        // Parse locally before sending a single version-checked PUT to the original endpoint.
        let parser = try command(["patch", "--local", "-f", "-", "--type=merge", "-p", "{}", "-o=json"], context: context)
        let parsed = try await parser.run(failure: .invalidYAML, input: Data(yaml.utf8))
        let body = try resource.manifestUpdate(parsed, version: version)
        try Task.checkCancellation()
        let request = try command(["replace", "--raw=\(path)", "-f", "-", "--request-timeout=20s"], context: context)
        let response = try await request.run(failure: .requestFailed, input: body)
        return try resource.manifest(response)
    }

    func podDetails(pod: KubernetesResource, context: String) async throws -> KubernetesPodDetails {
        guard pod.kind == .pods, Self.validName(pod.id) else { throw KubernetesError.invalidTarget }
        try validate(pod, container: nil)
        let namespace = "/namespaces/\(pod.namespace)"
        let path = "\(namespace)/pods/\(pod.name)"
        // Events and Metrics API access are independent of permission to read the pod.
        async let events = try? list("/api/v1\(namespace)/events?fieldSelector=involvedObject.uid%3D\(pod.id)",
                                     context: context, timeout: 5)
        async let metrics = try? get("/apis/metrics.k8s.io/v1beta1\(path)", context: context, timeout: 5)
        let data = try await get("/api/v1\(path)", context: context)
        let details = try await KubernetesPodDetails(pod: pod, data: data, events: events, metrics: metrics)
        try Task.checkCancellation()
        return details
    }

    func logPath(pod: KubernetesResource, container: String?, follow: Bool) throws -> String {
        guard pod.kind == .pods else { throw KubernetesError.invalidTarget }
        try validate(pod, container: container, forLogs: true)
        var path = "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)/log?"
        path += follow ? "follow=true&tailLines=500" : "tailLines=500&limitBytes=1048576"
        if let container { path += "&container=\(container)" }
        return path
    }

    @discardableResult
    func verifyLogTarget(_ pod: KubernetesResource, context: String, container: String? = nil) async throws -> Bool {
        let path = "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)"
        let data = try await get(path, context: context)
        try Task.checkCancellation()
        return try pod.validateLogIdentity(data, container: container)
    }

    func followLogs(pod: KubernetesResource, context: String,
                    container: String?) async throws -> AsyncThrowingStream<String, any Error> {
        let path = try logPath(pod: pod, container: container, follow: true)
        try await verifyLogTarget(pod, context: context, container: container)
        return try command(["get", "--raw=\(path)"], context: context).streamLogs()
    }

    func logs(pod: KubernetesResource, context: String, container: String?, previous: Bool = false) async throws -> String {
        var path = try logPath(pod: pod, container: container, follow: false)
        if previous { path += "&previous=true" }
        try await verifyLogTarget(pod, context: context, container: previous ? nil : container)
        let data = try await get(path, context: context)
        try await verifyLogTarget(pod, context: context)
        return String(decoding: data, as: UTF8.self)
    }

    func shell(pod: KubernetesResource, context: String, container: String?,
               command: String = "/bin/sh") throws -> KubernetesCommand {
        guard pod.kind == .pods, !command.isEmpty, !command.utf8.contains(0) else { throw KubernetesError.invalidTarget }
        try validate(pod, container: container)
        if isLab {
            guard contexts.contains(where: { $0.name == context }) else { throw KubernetesError.invalidTarget }
            return KubernetesCommand(workspace: workspace,
                                     options: ["-c", KubernetesCommand.labShell, "lab-shell",
                                               pod.namespace, pod.name, container ?? "default"],
                                     simulatedShell: true)
        }
        var options = ["exec", "--namespace=\(pod.namespace)", "-it", pod.name]
        if let container { options.append("--container=\(container)") }
        var launch = try self.command(options + ["--", command], context: context)
        launch.target = pod
        launch.targetContext = context
        launch.shellCheck = true
        return launch
    }

    func portForward(resource: KubernetesResource, context: String,
                     localPort: Int, remotePort: Int) throws -> KubernetesCommand {
        guard [.pods, .services].contains(resource.kind),
              (1...65535).contains(localPort), (1...65535).contains(remotePort) else { throw KubernetesError.invalidPort }
        try validate(resource, container: nil)
        var launch = try command(["port-forward", "--address=127.0.0.1", "--namespace=\(resource.namespace)",
                            "\(resource.kind.rawValue)/\(resource.name)", "\(localPort):\(remotePort)"], context: context)
        launch.target = resource
        launch.targetContext = context
        return launch
    }
}
