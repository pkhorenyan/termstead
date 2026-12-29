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
    case unavailable = "The bundled kubectl executable is missing."
    case invalidConfig = "Invalid kubeconfig. Check the clusters, users and contexts."
    case insecureServer = "Use an HTTPS API server. Plain HTTP is allowed only on localhost."
    case externalFiles = "Use a self-contained kubeconfig with embedded certificates, keys and tokens."
    case plugins = "Kubeconfig authentication plugins are not supported. Use an embedded credential."
    case invalidTarget = "Invalid Kubernetes context, namespace, resource or container."
    case invalidPort = "Choose a pod or service and ports between 1 and 65535."
    case requestFailed = "Kubernetes request failed. Check the connection, certificates and access permissions."
    case forbidden = "Access denied. The current Kubernetes identity lacks permission for this request."
    case unauthorized = "Kubernetes rejected the credentials. Check that they are valid and have not expired."
    case invalidResponse = "The Kubernetes API returned an invalid response."
    case replacedPod = "This pod has been replaced. Refresh the pod list and select it again."
    case tooLarge = "Kubernetes data exceeds the size limit. Try a smaller configuration or namespace."

    var errorDescription: String? { rawValue }

    static func requestError(_ message: String) -> KubernetesError {
        if message.contains("(Forbidden)") { return .forbidden }
        if message.contains("(Unauthorized)") || message.contains("You must be logged in") { return .unauthorized }
        return .requestFailed
    }
}

/// Keep this value alive while the terminal or port forward uses its private kubeconfig.
struct KubernetesCommand: Sendable {
    fileprivate let workspace: KubernetesWorkspace
    fileprivate let options: [String]
    var executable: String { workspace.executable }
    var arguments: [String] { ["--kubeconfig=\(workspace.config.path)"] + options }
    var environment: [String: String] {
        ["HOME": workspace.directory.path, "TMPDIR": workspace.directory.path,
         "KUBECTL_KUBERC": "false", "KUBERC": "off", "PATH": "/usr/bin:/bin",
         "LANG": "en_US.UTF-8", "TERM": "xterm-256color"]
    }

    fileprivate func run(failure: KubernetesError) async throws -> Data {
        let process = Process()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await BlockingWork.run {
                let output = Pipe(), errors = Pipe()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = environment
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = failure == .requestFailed ? errors : FileHandle.nullDevice
                try process.run()
                let timeout = DispatchWorkItem {
                    if process.isRunning { process.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
                // Drain both streams concurrently. Neither parser errors nor arbitrary
                // server responses are safe to display verbatim.
                let result = OSAllocatedUnfairLock(initialState: failure)
                let group = DispatchGroup()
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
                defer {
                    timeout.cancel()
                    if process.isRunning {
                        process.terminate()
                        process.waitUntilExit()
                    }
                }

                var data = Data()
                while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                    guard data.count + chunk.count <= 32 * 1024 * 1024 else { throw KubernetesError.tooLarge }
                    data.append(chunk)
                }
                process.waitUntilExit()
                group.wait()
                guard process.terminationStatus == 0 else { throw result.withLock { $0 } }
                return data
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

private final class KubernetesWorkspace: Sendable {
    let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/kubectl").path
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("kube-\(UUID())", isDirectory: true)
    let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var config: URL { directory.appendingPathComponent("config") }

    init(text: String) throws {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw KubernetesError.unavailable }
        guard text.utf8.count <= 8 * 1024 * 1024 else { throw KubernetesError.tooLarge }
        try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: config.path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            try? FileManager.default.removeItem(at: directory)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

final class KubernetesClient: Sendable {
    private let workspace: KubernetesWorkspace
    let contexts: [KubernetesContext]
    let currentContext: String

    private init(workspace: KubernetesWorkspace, contexts: [KubernetesContext], currentContext: String) {
        self.workspace = workspace
        self.contexts = contexts
        self.currentContext = currentContext
    }

    static func cleanWorkspaces() {
        try? FileManager.default.removeItem(at: KubernetesWorkspace.root)
    }

    static func open(config: String) async throws -> KubernetesClient {
        let workspace = try await BlockingWork.run { try KubernetesWorkspace(text: config) }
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
        return KubernetesClient(workspace: workspace, contexts: parsed.contexts, currentContext: parsed.currentContext)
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

    private static func validName(_ value: String) -> Bool {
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

    func namespaces(context: String) async throws -> [String] {
        let data = try await get("/api/v1/namespaces", context: context)
        let namespaces = try KubernetesResource.items(data).compactMap { item in
            (item["metadata"] as? [String: Any])?["name"] as? String
        }
        return namespaces.filter(Self.validName).sorted()
    }

    func dashboard(context: String) async -> KubernetesDashboard {
        async let metrics = try? get("/apis/metrics.k8s.io/v1beta1/nodes", context: context, timeout: 5)
        var lists: [KubernetesKind: Data] = [:]
        var workloads: [KubernetesKind: Int] = [:]
        // Each request starts a kubectl process. Bound the fan-out while keeping RBAC failures independent.
        await withTaskGroup(of: (KubernetesKind, Data?).self) { group in
            var requests = ([.nodes, .pods, .events] + KubernetesDashboard.workloadKinds).makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let kind = requests.next() else { return }
                group.addTask {
                    let filter = kind == .events ? "?fieldSelector=type%3DWarning" : ""
                    let data = try? await self.get("\(kind.api)/\(kind.rawValue)\(filter)", context: context, timeout: 5)
                    return (kind, data)
                }
            }
            for _ in 0..<3 { enqueue() }
            while let (kind, result) = await group.next() {
                enqueue()
                guard let result else { continue }
                if KubernetesDashboard.workloadKinds.contains(kind) {
                    workloads[kind] = try? KubernetesResource.items(result).count
                } else {
                    lists[kind] = result
                }
            }
        }
        return await KubernetesDashboard(nodes: lists[.nodes], metrics: metrics, pods: lists[.pods],
                                         events: lists[.events], workloads: workloads)
    }

    func resources(_ kind: KubernetesKind, context: String, namespace: String?) async throws -> [KubernetesResource] {
        var path = ""
        if let namespace, kind.namespaced {
            guard Self.validName(namespace) else { throw KubernetesError.invalidTarget }
            path += "/namespaces/\(namespace)"
        }
        let endpoint = "\(path)/\(kind.rawValue)"
        if kind == .pods {
            async let metrics = try? get("/apis/metrics.k8s.io/v1beta1\(endpoint)", context: context, timeout: 5)
            async let events = try? get("/api/v1\(path)/events?fieldSelector=type%3DWarning", context: context, timeout: 5)
            let data = try await get(kind.api + endpoint, context: context)
            return try await KubernetesResource.parseList(data, kind: kind, metrics: metrics, events: events)
        }
        let data = try await get(kind.api + endpoint, context: context)
        return try KubernetesResource.parseList(data, kind: kind)
    }

    private func validate(_ resource: KubernetesResource, container: String?) throws {
        guard Self.validName(resource.name), Self.validName(resource.namespace) else { throw KubernetesError.invalidTarget }
        if let container, !Self.validName(container) || !resource.containers.contains(container) {
            throw KubernetesError.invalidTarget
        }
    }

    func podDetails(pod: KubernetesResource, context: String) async throws -> KubernetesPodDetails {
        guard pod.kind == .pods, Self.validName(pod.id) else { throw KubernetesError.invalidTarget }
        try validate(pod, container: nil)
        let namespace = "/namespaces/\(pod.namespace)"
        let path = "\(namespace)/pods/\(pod.name)"
        // Events and Metrics API access are independent of permission to read the pod.
        async let events = try? get("/api/v1\(namespace)/events?fieldSelector=involvedObject.uid%3D\(pod.id)",
                                    context: context, timeout: 5)
        async let metrics = try? get("/apis/metrics.k8s.io/v1beta1\(path)", context: context, timeout: 5)
        let data = try await get("/api/v1\(path)", context: context)
        let details = try await KubernetesPodDetails(pod: pod, data: data, events: events, metrics: metrics)
        try Task.checkCancellation()
        return details
    }

    func logs(pod: KubernetesResource, context: String, container: String?, previous: Bool = false) async throws -> String {
        guard pod.kind == .pods else { throw KubernetesError.invalidTarget }
        try validate(pod, container: container)
        var path = "/api/v1/namespaces/\(pod.namespace)/pods/\(pod.name)/log?tailLines=500&limitBytes=1048576"
        if let container { path += "&container=\(container)" }
        if previous { path += "&previous=true" }
        return try await String(decoding: get(path, context: context), as: UTF8.self)
    }

    func shell(pod: KubernetesResource, context: String, container: String?,
               command: String = "/bin/sh") throws -> KubernetesCommand {
        guard pod.kind == .pods, !command.isEmpty, !command.utf8.contains(0) else { throw KubernetesError.invalidTarget }
        try validate(pod, container: container)
        var options = ["exec", "--namespace=\(pod.namespace)", "-it", pod.name]
        if let container { options.append("--container=\(container)") }
        return try self.command(options + ["--", command], context: context)
    }

    func portForward(resource: KubernetesResource, context: String,
                     localPort: Int, remotePort: Int) throws -> KubernetesCommand {
        guard [.pods, .services].contains(resource.kind),
              (1...65535).contains(localPort), (1...65535).contains(remotePort) else { throw KubernetesError.invalidPort }
        try validate(resource, container: nil)
        return try command(["port-forward", "--address=127.0.0.1", "--namespace=\(resource.namespace)",
                            "\(resource.kind.rawValue)/\(resource.name)", "\(localPort):\(remotePort)"], context: context)
    }
}
