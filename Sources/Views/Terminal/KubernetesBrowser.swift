import Foundation
import Observation

@MainActor
@Observable
final class KubernetesBrowser {
    private(set) var client: KubernetesClient?
    private(set) var context: KubernetesContext?
    private(set) var namespaces: [String] = []
    private(set) var loadingNamespaces = false
    private(set) var namespaceError: String?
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
    var autoRefresh = true
    var logTabs: [KubernetesLogTab] = []
    var activeLog: KubernetesLogTab? {
        didSet {
            if let activeLog {
                lastPodID = activeLog.pod.id
            } else if lastPodID == oldValue?.pod.id {
                lastPodID = nil
            }
        }
    }
    var logHeight: CGFloat = 240
    var search = ""
    var unhealthyOnly = false
    var nodeFilter: String?
    private(set) var workload: KubernetesResource?

    func showChildren(of resource: KubernetesResource, kind: KubernetesKind) {
        showsDashboard = false
        self.kind = kind
        namespace = resource.namespace
        reload(reset: true, workload: resource)
    }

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
    var checkedResources: Set<String> = []
    @ObservationIgnored var manifestWindow: ManifestWindow?
    struct WorkloadChange {
        let resource: KubernetesResource
        let action: WorkloadAction
    }

    var workloadChange: WorkloadChange?
    private(set) var rollout: KubernetesResource?
    private(set) var rolloutMessage: String?
    private(set) var updatingWorkload = false
    @ObservationIgnored private var rolloutTask: Task<Void, Never>?

    func dismissRollout() {
        rolloutTask?.cancel()
        rolloutTask = nil
        rollout = nil
        rolloutMessage = nil
        updatingWorkload = false
    }

    func updateWorkload(_ resource: KubernetesResource, action: WorkloadAction) {
        guard let client, let context, !updatingWorkload, workloadChange?.resource == resource else { return }
        guard let requested = workloadChange?.action else { return }
        if case .scale = requested {
            guard case .scale = action else { return }
        } else if requested != action { return }
        workloadChange = nil
        updatingWorkload = true
        rollout = resource
        rolloutMessage = action.title + "…"
        let navigation = navigationRevision
        rolloutTask = Task { [weak self] in
            do {
                var current = try await client.updateWorkload(resource, context: context.name, action: action)
                for attempt in 0...120 {
                    guard !Task.isCancelled, let self else { return }
                    self.rollout = current
                    self.rolloutMessage = nil
                    if self.kind == current.kind, let index = self.resources.firstIndex(where: { $0.id == current.id }) {
                        // A list started before this response can contain an older version.
                        if self.loading && self.navigationRevision == navigation {
                            self.request?.cancel()
                            self.loading = false
                        }
                        self.resources[index] = current
                        if self.selected?.id == current.id { self.selected = current }
                    }
                    if current.id != resource.id {
                        self.updatingWorkload = false
                        if self.navigationRevision == navigation {
                            self.openRelated(.jobs, name: current.name, namespace: current.namespace, uid: current.id)
                        }
                        return
                    }
                    if current.rolloutFinished {
                        self.updatingWorkload = false
                        if self.navigationRevision == navigation { self.reload() }
                        return
                    }
                    if attempt == 120 {
                        self.rolloutMessage = "Tracking timed out · " + current.rollout
                        self.updatingWorkload = false
                        return
                    }
                    try await Task.sleep(for: .seconds(2))
                    current = try await client.workload(current, context: context.name)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.rolloutMessage = error.localizedDescription
                self.updatingWorkload = false
            }
        }
    }

    var pendingPodDeletion: KubernetesResource?
    private(set) var deletingPod = false
    @ObservationIgnored private var deletionTask: Task<Void, Never>?

    func deletePod(_ pod: KubernetesResource) {
        guard let client, let context, pendingPodDeletion == pod, !deletingPod else { return }
        pendingPodDeletion = nil
        deletingPod = true
        let navigation = navigationRevision
        deletionTask = Task {
            defer { deletingPod = false }
            do {
                try await client.deletePod(pod, context: context.name)
                guard !Task.isCancelled, self.context == context else { return }
                if selected?.id == pod.id { selected = nil }
                checkedResources.remove(pod.id)
                if navigation == navigationRevision { reload() }
            } catch {
                guard !Task.isCancelled, self.context == context else { return }
                operationError = error.localizedDescription
            }
        }
    }

    enum Maintenance: Equatable {
        case cordon(KubernetesResource)
        case drain(KubernetesResource)
        case rollback(KubernetesResource, KubernetesResource)

        var resource: KubernetesResource {
            switch self {
            case .cordon(let resource), .drain(let resource), .rollback(let resource, _): resource
            }
        }

        var title: String {
            switch self {
            case .cordon(let node): node.unschedulable ? "Uncordon" : "Cordon"
            case .drain: "Drain"
            case .rollback: "Roll Back"
            }
        }
    }

    var maintenance: Maintenance?
    private(set) var maintenanceRunning = false
    private(set) var maintenanceProgress: [String] = []
    private(set) var maintenanceError: String?
    @ObservationIgnored private var maintenanceTask: Task<Void, Never>?

    func runMaintenance(_ action: Maintenance, plan: KubernetesDrainPlan?) {
        guard let client, let context, maintenance == action, !maintenanceRunning else { return }
        maintenanceRunning = true
        maintenanceProgress = []
        maintenanceError = nil
        let navigation = navigationRevision
        maintenanceTask = Task {
            defer { maintenanceRunning = false }
            do {
                let updated: KubernetesResource
                switch action {
                case .cordon(let node):
                    updated = try await client.setCordoned(node, context: context.name, cordoned: !node.unschedulable)
                case .drain(let node):
                    guard let plan, plan.node.id == node.id, plan.canDrain else { throw KubernetesError.invalidTarget }
                    updated = try await client.drain(plan, context: context.name) { [weak self = self] message in
                        await self?.recordProgress(message)
                    }
                case .rollback(let deployment, let revision):
                    updated = try await client.rollback(deployment, context: context.name, to: revision)
                }
                guard !Task.isCancelled, self.context == context else { return }
                if case .rollback = action {
                    rollout = updated
                    rolloutMessage = nil
                }
                maintenance = nil
            } catch {
                guard !Task.isCancelled, self.context == context else { return }
                maintenanceError = error.localizedDescription
            }
            if navigation == navigationRevision { reload() }
        }
    }

    private func recordProgress(_ message: String) {
        maintenanceProgress.append(message)
    }

    func dismissMaintenance() {
        guard !maintenanceRunning else { return }
        maintenance = nil
        maintenanceError = nil
        maintenanceProgress = []
    }

    var showForwards = false
    var portPod: KubernetesResource?
    var selected: KubernetesResource? {
        didSet {
            if let selected, selected.kind == .pods { lastPodID = selected.id }
        }
    }

    // Closing details must preserve the last explicit selection, even with other logs open.
    private var lastPodID: String?
    var highlightedResourceID: String? {
        if let selected { return selected.id }
        return kind == .pods ? lastPodID : nil
    }

    func dismissTopPanel() -> Bool {
        if maintenance != nil { dismissMaintenance() }
        else if pendingPodDeletion != nil { pendingPodDeletion = nil }
        else if workloadChange != nil { workloadChange = nil }
        else if showForwards { showForwards = false }
        else if portPod != nil { portPod = nil }
        else if selected != nil { selected = nil }
        else { return false }
        return true
    }
    private(set) var scrollTarget: String?
    var operationError: String?
    @ObservationIgnored private var request: Task<Void, Never>?
    private(set) var navigationRevision = 0
    @ObservationIgnored private var namespaceRequest: Task<Void, Never>?

    var location: String? {
        guard let context else { return nil }
        let scope = showsDashboard || !kind.namespaced ? "Cluster" : namespace ?? "All namespaces"
        return "\(context.cluster) · \(context.name) · \(scope)"
    }

    private(set) var needsKubectl = false
    @ObservationIgnored private var pendingOpen: (account: String, keychain: KeychainStore, lab: String?, config: String?)?

    nonisolated static func loadConfig(account: String, keychain: any SessionSecretStore,
                                       lab: String?, config: String?) throws -> String? {
        try lab ?? config ?? keychain.readSecret(account)
    }

    func resumeAfterSetup() {
        guard needsKubectl, let pendingOpen else { return }
        open(account: pendingOpen.account, keychain: pendingOpen.keychain, lab: pendingOpen.lab,
             config: pendingOpen.config)
    }

    func open(account: String, keychain: KeychainStore, lab: String?, config: String? = nil) {
        pendingOpen = nil
        needsKubectl = false
        error = nil
        loading = true
        request = Task {
            do {
                let text = try await BlockingWork.run {
                    try Self.loadConfig(account: account, keychain: keychain, lab: lab, config: config)
                }
                guard !Task.isCancelled else { return }
                guard let text else {
                    error = "No kubeconfig found. Open Session Settings and choose a file."
                    loading = false
                    return
                }
                let loaded = try await KubernetesClient.open(config: text, isLab: lab != nil)
                guard !Task.isCancelled else { return }
                client = loaded
                if let initial = loaded.contexts.first(where: { $0.name == loaded.currentContext }) {
                    selectContext(initial)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? KubernetesError == .unavailable {
                    needsKubectl = true
                    pendingOpen = (account, keychain, lab, config)
                } else if error is KeychainStore.AccessError {
                    self.error = "Could not read the kubeconfig from Keychain. " + error.localizedDescription
                } else {
                    self.error = error.localizedDescription
                }
                loading = false
            }
        }
    }

    func selectContext(_ value: KubernetesContext) {
        guard client != nil, !maintenanceRunning else { return }
        dismissRollout()
        if context != value {
            logTabs.removeAll()
            activeLog = nil
        }
        context = value
        namespaces = [value.namespace]
        namespace = value.namespace
        kind = .pods
        showsDashboard = true
        refreshNamespaces()
        reload(reset: true)
    }

    func refreshNamespaces() {
        guard let client, let context else { return }
        namespaceRequest?.cancel()
        loadingNamespaces = true
        namespaceError = nil
        namespaceRequest = Task {
            do {
                let names = try await client.namespaces(context: context.name)
                guard !Task.isCancelled else { return }
                namespaces = Set(names + [context.namespace]).sorted()
            } catch {
                guard !Task.isCancelled else { return }
                namespaceError = error.localizedDescription
            }
            loadingNamespaces = false
        }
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
        guard autoRefresh else { return }
        guard !showsDashboard, kind == .pods, let client, let context else {
            await pollResources(every: 30)
            return
        }
        let scope = namespace
        let changes = Task {
            var delay = 5
            while !Task.isCancelled {
                let started = ContinuousClock.now
                do {
                    let stream = try client.watchPods(context: context.name, namespace: scope)
                    for try await chunk in stream {
                        guard !Task.isCancelled else { return }
                        if !chunk.allSatisfy(\.isWhitespace) { podsChanged = true }
                    }
                } catch KubernetesError.forbidden {
                    return
                } catch KubernetesError.unauthorized {
                    return
                } catch {
                    // A broken stream falls back to periodic refresh while reconnecting.
                }
                if ContinuousClock.now - started >= .seconds(30) { delay = 5 }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 2, 60)
            }
        }
        defer { changes.cancel() }
        podsChanged = false
        var ticks = 0
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, autoRefresh else { return }
            ticks += 1
            if !loading && (ticks >= 30 || (podsChanged && ticks >= 10)) {
                podsChanged = false
                ticks = 0
                reload()
            }
        }
    }

    @ObservationIgnored private var podsChanged = false

    private func pollResources(every seconds: Int) async {
        while autoRefresh && !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled, autoRefresh else { return }
            if !loading && client != nil { reload() }
        }
    }

    func reload(reset: Bool = false, target: KubernetesResource.PodTarget? = nil,
                related: (name: String, uid: String?)? = nil, workload: KubernetesResource? = nil) {
        guard let client, let context else { return }
        request?.cancel()
        if reset {
            navigationRevision += 1
            search = ""
            unhealthyOnly = false
            nodeFilter = nil
            self.workload = workload
            resources = []
            checkedResources.removeAll()
            selected = nil
            lastPodID = nil
            if let manifestWindow, !manifestWindow.hasPendingChanges { manifestWindow.close() }
            portPod = nil
            workloadChange = nil
            dismissMaintenance()
            pendingPodDeletion = nil
            scrollTarget = nil
            dashboard = nil
            updatedAt = nil
        }
        loading = true
        if reset { error = nil }
        request = Task {
            if showsDashboard {
                var result = await client.dashboard(context: context.name)
                if !result.hasData && (result.connectionError?.isTransientConnectionError ?? true) && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    result = await client.dashboard(context: context.name)
                }
                guard !Task.isCancelled else { return }
                guard result.hasData else {
                    error = (result.connectionError ?? .requestFailed).localizedDescription
                    loading = false
                    return
                }
                error = nil
                dashboard = result
                updatedAt = Date()
                loading = false
                return
            }
            do {
                let rows: [KubernetesResource]
                if let workload = self.workload {
                    rows = try await client.relatedResources(workload, context: context.name, kind: kind)
                } else {
                    rows = try await client.resources(kind, context: context.name, namespace: namespace)
                }
                guard !Task.isCancelled else { return }
                error = nil
                if resources != rows { resources = rows }
                if !updatingWorkload, rolloutMessage == nil, let rollout,
                   let refreshed = rows.first(where: { $0.id == rollout.id }) {
                    self.rollout = refreshed
                }
                checkedResources.formIntersection(rows.map(\.id))
                if let lastPodID, !rows.contains(where: { $0.id == lastPodID }) {
                    self.lastPodID = nil
                }
                revision += 1
                if let related {
                    selected = rows.first {
                        $0.name == related.name && (related.uid == nil || $0.id == related.uid)
                    }
                    scrollTarget = selected?.id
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
        forward.start()
        forwards.append(forward)
        showForwards = true
    }

    func stop(_ forward: KubernetesForward) {
        forward.stop()
        forwards.removeAll { $0 === forward }
    }

    func close() {
        pendingOpen = nil
        portPod = nil
        showForwards = false
        maintenanceTask?.cancel()
        maintenance = nil
        deletionTask?.cancel()
        pendingPodDeletion = nil
        dismissRollout()
        workloadChange = nil
        manifestWindow?.close()
        request?.cancel()
        namespaceRequest?.cancel()
        for forward in forwards { forward.stop() }
        forwards.removeAll()
        client?.close()
        client = nil
    }
}

@MainActor
@Observable
final class KubernetesForward: Identifiable {
    let label: String
    let local: Int
    let remote: Int
    private(set) var status = "Starting…"
    var isActive: Bool { ready && process.isRunning }
    var hasFailed: Bool { failure != nil }
    var address: String { "127.0.0.1:\(local)" }
    var browserURL: URL? {
        guard ready, process.isRunning else { return nil }
        return PortForward(bindAddress: "127.0.0.1", listenPort: local, destinationPort: remote).browserURL
    }
    private var ready = false
    private var diagnostic = ""
    private var failure: String?
    @ObservationIgnored private let command: KubernetesCommand
    @ObservationIgnored private let process = Process()
    @ObservationIgnored private var preparation: Task<Void, Never>?

    init(command: KubernetesCommand, label: String, local: Int, remote: Int) {
        self.command = command
        self.label = label
        self.local = local
        self.remote = remote
    }

    func start() {
        preparation = Task { [weak self, command] in
            do {
                try await command.verifyTarget()
                guard let self, !Task.isCancelled else { return }
                preparation = nil
                try launch()
            } catch {
                guard let self, !Task.isCancelled else { return }
                preparation = nil
                failure = error.localizedDescription
                status = error.localizedDescription
            }
        }
    }

    private func launch() throws {
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let chunk = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.receive(chunk) }
        }
        process.terminationHandler = { [weak self] process in
            let success = process.terminationStatus == 0
            Task { @MainActor in
                guard let self else { return }
                self.ready = false
                if !success && self.failure == nil { self.failure = "Failed · Check access and pod availability" }
                self.status = success ? "Stopped" : self.failure ?? "Stopped"
            }
        }
        do {
            try command.start(process)
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            throw error
        }
    }

    private func receive(_ chunk: String) {
        diagnostic = String((diagnostic + chunk).suffix(4096))
        if diagnostic.contains("Forwarding from 127.0.0.1:") && process.isRunning {
            ready = true
            status = "Active"
        }
        let message = diagnostic.lowercased()
        if message.contains("address already in use") {
            failure = "Local port already in use"
        } else if message.contains("forbidden") || message.contains("unauthorized") {
            failure = "Access denied"
        } else if message.contains("connection refused") {
            failure = "Connection refused · Check the target port"
        } else if message.contains("not found") || message.contains("lost connection to pod") {
            failure = "Pod or service unavailable"
        } else if message.contains("not running") {
            failure = "Pod is not running"
        }
        if let failure { status = failure }
    }

    func stop() {
        preparation?.cancel()
        preparation = nil
        if process.isRunning { process.terminate() }
    }
}


extension WorkloadAction {
    var title: String {
        switch self {
        case .restart: "Restart"
        case .scale: "Scale"
        case .pause: "Pause"
        case .resume: "Resume"
        case .run: "Run now"
        case .retry: "Retry"
        }
    }
}
