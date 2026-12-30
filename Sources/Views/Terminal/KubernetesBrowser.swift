import Foundation
import Observation

@MainActor
@Observable
final class KubernetesBrowser {
    private(set) var client: KubernetesClient?
    private(set) var context: KubernetesContext?
    private(set) var namespaces: [String] = []
    private(set) var namespace: String?
    private(set) var kind: KubernetesKind = .pods
    private(set) var showsDashboard = true
    private(set) var dashboard: KubernetesDashboard?
    private(set) var updatedAt: Date?
    private(set) var resources: [KubernetesResource] = []
    private(set) var revision = 0
    private(set) var loading = false
    private(set) var error: String?
    private(set) var forwards: [KubernetesForward] = []
    var autoRefresh = false
    var search = ""
    var unhealthyOnly = false
    var nodeFilter: String?

    func showUnhealthyPods() {
        selectKind(.pods)
        unhealthyOnly = true
    }

    func showPods(on node: String) {
        selectKind(.pods, allNamespaces: true)
        nodeFilter = node
    }

    func openRelated(_ kind: KubernetesKind, name: String, namespace: String?, uid: String? = nil) {
        showsDashboard = false
        self.kind = kind
        if kind.namespaced { self.namespace = namespace }
        reload(reset: true, related: (name, uid))
    }
    var checkedPods: Set<String> = []
    @ObservationIgnored var manifestWindow: ManifestWindow?
    var portPod: KubernetesResource?
    var selected: KubernetesResource?

    func dismissTopPanel() -> Bool {
        if portPod != nil { portPod = nil }
        else if selected != nil { selected = nil }
        else { return false }
        return true
    }
    private(set) var scrollTarget: String?
    var operationError: String?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var namespaceRequest: Task<Void, Never>?

    var location: String? {
        guard let context else { return nil }
        let scope = showsDashboard || !kind.namespaced ? "Cluster" : namespace ?? "All namespaces"
        return "\(context.cluster) · \(context.name) · \(scope)"
    }

    func open(account: String, keychain: KeychainStore, lab: String?) {
        loading = true
        request = Task {
            do {
                guard let text = try await BlockingWork.run({ lab ?? keychain.secret(for: account) }) else {
                    error = "No kubeconfig found. Open Session Settings and choose a file."
                    loading = false
                    return
                }
                let loaded = try await KubernetesClient.open(config: text)
                guard !Task.isCancelled else { return }
                client = loaded
                if let initial = loaded.contexts.first(where: { $0.name == loaded.currentContext }) {
                    selectContext(initial)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                loading = false
            }
        }
    }

    func selectContext(_ value: KubernetesContext) {
        guard let client else { return }
        context = value
        namespaces = [value.namespace]
        namespace = value.namespace
        kind = .pods
        showsDashboard = true
        namespaceRequest?.cancel()
        namespaceRequest = Task {
            let names = try? await client.namespaces(context: value.name)
            guard !Task.isCancelled else { return }
            namespaces = Set((names ?? []) + [value.namespace]).sorted()
        }
        reload(reset: true)
    }

    func selectNamespace(_ value: String?) {
        namespace = value
        reload(reset: true)
    }

    func showDashboard() {
        showsDashboard = true
        reload(reset: true)
    }

    func selectKind(_ value: KubernetesKind, allNamespaces: Bool = false) {
        showsDashboard = false
        if allNamespaces { namespace = nil }
        kind = value
        reload(reset: true)
    }

    func openPod(_ target: KubernetesResource.PodTarget) {
        showsDashboard = false
        kind = .pods
        namespace = target.namespace
        reload(reset: true, target: target)
    }

    func refreshWhileVisible() async {
        while autoRefresh && !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard !Task.isCancelled, autoRefresh else { return }
            if !loading && client != nil { reload() }
        }
    }

    func reload(reset: Bool = false, target: KubernetesResource.PodTarget? = nil,
                related: (name: String, uid: String?)? = nil) {
        guard let client, let context else { return }
        request?.cancel()
        if reset {
            search = ""
            unhealthyOnly = false
            nodeFilter = nil
            resources = []
            checkedPods.removeAll()
            selected = nil
            manifestWindow?.close()
            portPod = nil
            scrollTarget = nil
            dashboard = nil
            updatedAt = nil
        }
        loading = true
        error = nil
        request = Task {
            if showsDashboard {
                let result = await client.dashboard(context: context.name)
                guard !Task.isCancelled else { return }
                dashboard = result
                updatedAt = Date()
                loading = false
                return
            }
            do {
                let rows = try await client.resources(kind, context: context.name, namespace: namespace)
                guard !Task.isCancelled else { return }
                resources = rows
                checkedPods.formIntersection(rows.map(\.id))
                revision += 1
                if let related {
                    selected = rows.first {
                        $0.name == related.name && (related.uid == nil || $0.id == related.uid)
                    }
                    if selected == nil { operationError = "Resource unavailable or replaced." }
                } else if let target {
                    selected = rows.first(where: target.matches)
                    scrollTarget = selected?.id
                    if selected == nil {
                        operationError = "This pod has been removed or replaced. Check the latest events."
                    }
                } else if let id = selected?.id {
                    selected = rows.first { $0.id == id }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    func forward(_ resource: KubernetesResource, local: Int, remote: Int) throws {
        guard let client, let context else { return }
        let command = try client.portForward(resource: resource, context: context.name,
                                             localPort: local, remotePort: remote)
        let forward = KubernetesForward(command: command, label: "\(context.name) · \(resource.namespace)/\(resource.name)",
                                        local: local, remote: remote)
        try forward.start()
        forwards.append(forward)
    }

    func stop(_ forward: KubernetesForward) {
        forward.stop()
        forwards.removeAll { $0 === forward }
    }

    func close() {
        manifestWindow?.close()
        request?.cancel()
        namespaceRequest?.cancel()
        for forward in forwards { forward.stop() }
        forwards.removeAll()
    }
}

@MainActor
@Observable
final class KubernetesForward: Identifiable {
    let label: String
    let local: Int
    let remote: Int
    private(set) var status = "Starting…"
    @ObservationIgnored private let command: KubernetesCommand
    @ObservationIgnored private let process = Process()

    init(command: KubernetesCommand, label: String, local: Int, remote: Int) {
        self.command = command
        self.label = label
        self.local = local
        self.remote = remote
    }

    func start() throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            if String(decoding: data, as: UTF8.self).contains("Forwarding from 127.0.0.1:") {
                Task { @MainActor in
                    if self?.process.isRunning == true { self?.status = "Active" }
                }
            }
        }
        process.terminationHandler = { [weak self, command] process in
            let success = process.terminationStatus == 0
            Task { @MainActor in self?.status = success ? "Stopped" : "Failed" }
            withExtendedLifetime(command) {}
        }
        try process.run()
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }
}
