import Foundation

enum WorkloadAction: Hashable, Sendable {
    case restart, scale(Int), pause, resume, run, retry
}

enum KubernetesKind: String, CaseIterable, Identifiable, Sendable {
    case pods, deployments
    case replicaSets = "replicasets"
    case statefulSets = "statefulsets"
    case daemonSets = "daemonsets"
    case jobs
    case cronJobs = "cronjobs"
    case services, ingresses
    case secrets
    case configMaps = "configmaps"
    case persistentVolumeClaims = "persistentvolumeclaims"
    case nodes, events, namespaces, roles
    case endpointSlices = "endpointslices"
    case ingressClasses = "ingressclasses"
    case networkPolicies = "networkpolicies"
    case persistentVolumes = "persistentvolumes"
    case storageClasses = "storageclasses"
    case resourceQuotas = "resourcequotas"
    case limitRanges = "limitranges"
    case horizontalPodAutoscalers = "horizontalpodautoscalers"
    case podDisruptionBudgets = "poddisruptionbudgets"
    case priorityClasses = "priorityclasses"
    case serviceAccounts = "serviceaccounts"
    case roleBindings = "rolebindings"
    case clusterRoles = "clusterroles"
    case clusterRoleBindings = "clusterrolebindings"

    static let groups: [(title: String, kinds: [Self], symbol: String)] = [
        ("Cluster", [.nodes, .namespaces, .events], "server.rack"),
        ("Workloads", [.pods, .deployments, .replicaSets, .statefulSets, .daemonSets, .jobs, .cronJobs], "square.stack.3d.up"),
        ("Network", [.services, .ingresses, .ingressClasses, .endpointSlices, .networkPolicies], "network"),
        ("Storage", [.persistentVolumeClaims, .persistentVolumes, .storageClasses], "externaldrive"),
        ("Configuration", [.configMaps, .secrets, .resourceQuotas, .limitRanges, .horizontalPodAutoscalers,
                           .podDisruptionBudgets, .priorityClasses], "gearshape"),
        ("Access", [.serviceAccounts, .roles, .roleBindings, .clusterRoles, .clusterRoleBindings], "person.badge.key")
    ]

    var id: String { rawValue }
    var namespaced: Bool {
        switch self {
        case .nodes, .namespaces, .ingressClasses, .persistentVolumes, .storageClasses,
             .priorityClasses, .clusterRoles, .clusterRoleBindings: false
        default: true
        }
    }
    var isController: Bool { KubernetesDashboard.workloadKinds.contains(self) }

    var title: String {
        switch self {
        case .replicaSets: "ReplicaSets"
        case .statefulSets: "StatefulSets"
        case .daemonSets: "DaemonSets"
        case .cronJobs: "CronJobs"
        case .configMaps: "ConfigMaps"
        case .persistentVolumeClaims: "PersistentVolumeClaims"
        case .endpointSlices: "EndpointSlices"
        case .ingressClasses: "IngressClasses"
        case .networkPolicies: "NetworkPolicies"
        case .persistentVolumes: "PersistentVolumes"
        case .storageClasses: "StorageClasses"
        case .resourceQuotas: "ResourceQuotas"
        case .limitRanges: "LimitRanges"
        case .horizontalPodAutoscalers: "HorizontalPodAutoscalers"
        case .podDisruptionBudgets: "PodDisruptionBudgets"
        case .priorityClasses: "PriorityClasses"
        case .serviceAccounts: "ServiceAccounts"
        case .roleBindings: "RoleBindings"
        case .clusterRoles: "ClusterRoles"
        case .clusterRoleBindings: "ClusterRoleBindings"
        default: rawValue.capitalized
        }
    }

    var singularTitle: String {
        switch self {
        case .ingresses: "Ingress"
        case .ingressClasses, .storageClasses, .priorityClasses: String(title.dropLast(2))
        case .networkPolicies: "NetworkPolicy"
        default: String(title.dropLast())
        }
    }

    var api: String {
        switch self {
        case .deployments, .replicaSets, .statefulSets, .daemonSets: "/apis/apps/v1"
        case .jobs, .cronJobs: "/apis/batch/v1"
        case .ingresses, .ingressClasses, .networkPolicies: "/apis/networking.k8s.io/v1"
        case .endpointSlices: "/apis/discovery.k8s.io/v1"
        case .storageClasses: "/apis/storage.k8s.io/v1"
        case .priorityClasses: "/apis/scheduling.k8s.io/v1"
        case .horizontalPodAutoscalers: "/apis/autoscaling/v2"
        case .podDisruptionBudgets: "/apis/policy/v1"
        case .roles, .roleBindings, .clusterRoles, .clusterRoleBindings: "/apis/rbac.authorization.k8s.io/v1"
        default: "/api/v1"
        }
    }
}

struct KubernetesResource: Identifiable, Hashable, Sendable {
    private let uid: String?
    var id: String { uid ?? "\(kind.rawValue)/\(namespace)/\(name)" }
    let name: String
    let namespace: String
    let kind: KubernetesKind
    let status: String
    let detail: String
    private(set) var serviceAddress = ""
    private(set) var servicePorts = ""
    let age: String
    let ageSeconds: Int?
    let created: String?
    let labels: [String: String]
    private(set) var details: [KubernetesPodDetails.Row] = []
    let containers: [String]
    private(set) var logContainers: [String] = []
    let ports: [Int]
    private(set) var ready = ""
    private(set) var containerReadiness: [String: Bool] = [:]
    private(set) var warning: String?
    private(set) var podTarget: PodTarget?
    private(set) var backends: [Backend] = []
    private(set) var owner: Owner?
    private(set) var reference: Owner?
    private(set) var isUnhealthy = false
    private(set) var desiredReplicas: Int?
    private(set) var paused = false
    private(set) var strategy = ""
    private(set) var partition: Int?
    private(set) var workloadActions: [WorkloadAction] = []
    private(set) var rollout = ""
    private(set) var rolloutFinished = false
    private(set) var resourceVersion: String?
    private var deleting = false
    private var hasTemplateMetadata = false
    private var hasTemplateAnnotations = false
    private(set) var controllerHealth: ControllerHealth = .neutral
    fileprivate var controllerCounts: [KubernetesColumn: Int] = [:]
    fileprivate var lastRun: Date?
    private var lastRunText = ""

    enum ControllerHealth: Hashable, Sendable {
        case healthy, warning, failed, neutral
    }

    func controllerValue(_ column: KubernetesColumn) -> String {
        switch column {
        case .schedule: kind == .cronJobs ? detail : ""
        case .lastRun: lastRunText
        case .containers: containers.joined(separator: ", ")
        default: controllerCounts[column].map(String.init) ?? ""
        }
    }

    struct Owner: Hashable, Sendable {
        let kind: KubernetesKind
        let name: String
        let uid: String?
    }

    private var ownerReference: Owner? {
        guard let uid, !uid.isEmpty else { return nil }
        return Owner(kind: kind, name: name, uid: uid)
    }

    func relatedResources(
        kind target: KubernetesKind,
        load: (KubernetesKind, String) async throws -> [KubernetesResource]
    ) async throws -> [KubernetesResource] {
        guard let parent = ownerReference, !namespace.isEmpty else { throw KubernetesError.invalidTarget }
        let controllers: Set<Owner>
        switch (kind, target) {
        case (.deployments, .replicaSets), (.deployments, .pods):
            let sets = try await load(.replicaSets, namespace).filter {
                $0.namespace == namespace && $0.owner == parent
            }
            if target == .replicaSets { return sets }
            // A rolling update can leave pods under several revisions at once.
            controllers = Set(sets.compactMap(\.ownerReference))
        case (.replicaSets, .pods), (.statefulSets, .pods), (.daemonSets, .pods),
             (.jobs, .pods), (.cronJobs, .jobs):
            controllers = [parent]
        default:
            throw KubernetesError.invalidTarget
        }
        guard !controllers.isEmpty else { return [] }
        try Task.checkCancellation()
        return try await load(target, namespace).filter { child in
            guard child.kind == target, child.namespace == namespace, let owner = child.owner else { return false }
            return controllers.contains(owner)
        }
    }

    struct PodTarget: Hashable, Sendable {
        let namespace: String
        let name: String
        let uid: String

        func matches(_ resource: KubernetesResource) -> Bool {
            resource.kind == .pods && resource.namespace == namespace && resource.name == name && resource.id == uid
        }
    }

    struct Backend: Hashable, Sendable {
        let name: String
        let port: String
        let path: String
    }

    struct Endpoint: Hashable, Sendable {
        let address: String
        let port: String
        let ready: Bool?
        let podTarget: PodTarget?
    }

    func endpoints(from data: Data) throws -> [Endpoint] {
        guard kind == .services else { throw KubernetesError.invalidTarget }
        var result: [Endpoint] = []
        var seen: Set<Endpoint> = []
        for slice in try Self.items(data) {
            guard let metadata = slice["metadata"] as? Object, metadata["namespace"] as? String == namespace,
                  (metadata["labels"] as? Object)?["kubernetes.io/service-name"] as? String == name else { continue }
            // Manually managed slices may have no Service owner. Reject stale references after recreation.
            let owners = metadata["ownerReferences"] as? [Object] ?? []
            if let service = owners.first(where: { $0["kind"] as? String == "Service" }),
               service["name"] as? String != name || service["uid"] as? String != uid { continue }
            let ports = (slice["ports"] as? [Object] ?? []).map { port in
                let number = (port["port"] as? Int).map(String.init) ?? "*"
                let value = "\(number)/\(port["protocol"] as? String ?? "TCP")"
                let name = port["name"] as? String ?? ""
                return name.isEmpty ? value : "\(name) \(value)"
            }.joined(separator: ", ")
            for entry in slice["endpoints"] as? [Object] ?? [] {
                let ready = (entry["conditions"] as? Object)?["ready"] as? Bool
                var target: PodTarget?
                if let ref = entry["targetRef"] as? Object, ref["kind"] as? String == "Pod",
                   (ref["namespace"] as? String ?? namespace) == namespace,
                   let name = ref["name"] as? String, !name.isEmpty,
                   let uid = ref["uid"] as? String, !uid.isEmpty {
                    target = PodTarget(namespace: namespace, name: name, uid: uid)
                }
                for address in entry["addresses"] as? [String] ?? [] where !address.isEmpty {
                    let endpoint = Endpoint(address: address, port: ports, ready: ready, podTarget: target)
                    if seen.insert(endpoint).inserted { result.append(endpoint) }
                }
            }
        }
        return result
    }

    private(set) var previousContainers: [String] = []
    private(set) var restarts = ""
    private(set) var controller = ""
    struct NodeDetails: Hashable, Sendable {
        struct Capacity: Hashable, Sendable {
            let resource: String
            let total: String
            let allocatable: String
        }

        let annotations: [String]
        let conditions: [KubernetesPodDetails.Row]
        let conditionReasons: [String: String]
        let capacity: [Capacity]

        init(metadata: [String: Any], state: [String: Any]) {
            annotations = (metadata["annotations"] as? [String: String] ?? [:]).keys.sorted()
            var reasons: [String: String] = [:]
            conditions = (state["conditions"] as? [[String: Any]] ?? []).compactMap { condition in
                guard let type = condition["type"] as? String else { return nil }
                let reason = [condition["reason"], condition["message"]].compactMap { $0 as? String }
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                if !reason.isEmpty { reasons[type] = reason }
                return .init(label: type, value: condition["status"] as? String ?? "Unknown")
            }
            conditionReasons = reasons
            let totals = state["capacity"] as? [String: String] ?? [:]
            let available = state["allocatable"] as? [String: String] ?? [:]
            let standard = ["cpu", "memory", "ephemeral-storage", "hugepages-1Gi", "hugepages-2Mi", "pods"]
            let keys = Set(totals.keys).union(available.keys)
            let ordered = standard.filter(keys.contains) + keys.subtracting(standard).sorted()
            capacity = ordered.map { key in
                Capacity(resource: key, total: totals[key] ?? "—", allocatable: available[key] ?? "—")
            }
        }
    }

    private(set) var nodeSections: [KubernetesPodDetails.Section] = []
    private(set) var nodeDetails: NodeDetails?
    private(set) var unschedulable = false
    private(set) var taints: [String] = []
    private(set) var roles: [String] = []
    private(set) var nodeUsage: [KubernetesColumn: Double] = [:]
    private(set) var annotationKeys: [String] = []
    private(set) var revision: Int?
    private(set) var revisionSummary = ""
    private(set) var schedulingRules: [String: [String]] = [:]
    private(set) var node = ""
    private(set) var qos = ""
    private(set) var cpu = ""
    private(set) var memory = ""

    private typealias Object = [String: Any]

    static func items(_ data: Data) throws -> [[String: Any]] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? Object,
              let items = list["items"] as? [Object] else { throw KubernetesError.invalidResponse }
        return items
    }

    static func parseList(_ data: Data, kind: KubernetesKind, metrics: Data? = nil, events: Data? = nil) throws -> [KubernetesResource] {
        let now = Date()
        var usage: [String: Object] = [:]
        if kind == .pods || kind == .nodes, let metrics, let samples = try? items(metrics) {
            for sample in samples {
                guard let metadata = sample["metadata"] as? Object,
                      let name = metadata["name"] as? String else { continue }
                let namespace = metadata["namespace"] as? String ?? ""
                usage["\(namespace)/\(name)"] = sample
            }
        }
        var warnings: [String: String] = [:]
        if kind == .pods, let events, let entries = try? items(events) {
            for event in entries where event["type"] as? String == "Warning" {
                guard let object = event["involvedObject"] as? Object,
                      object["kind"] as? String == "Pod", let uid = object["uid"] as? String else { continue }
                warnings[uid] = event["reason"] as? String ?? "Warning"
            }
        }
        let rows = try items(data).map { item in
            var resource = try KubernetesResource(item, kind: kind, now: now, usage: usage)
            if kind == .pods { resource.warning = warnings[resource.id] }
            return resource
        }
        return rows.sorted { ($0.namespace, $0.name) < ($1.namespace, $1.name) }
    }

    static func warnings(_ data: Data) throws -> [KubernetesResource] {
        let now = Date()
        return try items(data).filter { $0["type"] as? String == "Warning" }
            .sorted { (eventTime($0) ?? "") > (eventTime($1) ?? "") }
            .map { try KubernetesResource($0, kind: .events, now: now, usage: [:]) }
    }

    private static func eventTime(_ item: Object) -> String? {
        (item["series"] as? Object)?["lastObservedTime"] as? String
            ?? item["lastTimestamp"] as? String ?? item["eventTime"] as? String
            ?? (item["metadata"] as? Object)?["creationTimestamp"] as? String
    }

    enum Health { case ready, succeeded, unhealthy }

    static func health(_ item: [String: Any], isPod: Bool) -> Health {
        let status = item["status"] as? Object ?? [:]
        if isPod {
            if status["phase"] as? String == "Succeeded" { return .succeeded }
            if (item["metadata"] as? Object)?["deletionTimestamp"] != nil { return .unhealthy }
        }
        let conditions = status["conditions"] as? [Object] ?? []
        let ready = conditions.contains { $0["type"] as? String == "Ready" && $0["status"] as? String == "True" }
        return ready ? .ready : .unhealthy
    }

    private init(_ item: Object, kind: KubernetesKind, now: Date, usage: [String: Object]) throws {
        guard let metadata = item["metadata"] as? Object, let name = metadata["name"] as? String else {
            throw KubernetesError.invalidResponse
        }
        let namespace = metadata["namespace"] as? String ?? ""
        self.name = name
        self.namespace = namespace
        self.kind = kind
        let uid = metadata["uid"] as? String
        self.uid = uid
        deleting = metadata["deletionTimestamp"] != nil
        let creation = metadata["creationTimestamp"] as? String
        created = creation
        labels = metadata["labels"] as? [String: String] ?? [:]
        let annotations = metadata["annotations"] as? [String: String] ?? [:]
        annotationKeys = annotations.keys.sorted()
        if kind.isController {
            revision = annotations["deployment.kubernetes.io/revision"].flatMap(Int.init)
            revisionSummary = annotations["kubernetes.io/change-cause"] ?? ""
        }
        let timestamp = kind == .events ? Self.eventTime(item) : creation
        (age, ageSeconds) = Self.age(of: Self.date(timestamp), now: now)
        let owners = metadata["ownerReferences"] as? [Object] ?? []
        if let reference = owners.first(where: { $0["controller"] as? Bool == true }),
           let type = reference["kind"] as? String, let name = reference["name"] as? String {
            controller = "\(type)/\(name)"
            if let parent = KubernetesKind.allCases.first(where: { $0.singularTitle == type }) {
                owner = Owner(kind: parent, name: name, uid: reference["uid"] as? String)
            }
        }

        if let sample = usage["\(namespace)/\(name)"],
           let identity = sample["metadata"] as? Object, (identity["uid"] as? String ?? uid) == uid {
            let samples = kind == .nodes ? [sample] : sample["containers"] as? [Object] ?? []
            cpu = Self.totalUsage(samples, resource: "cpu")
            memory = Self.totalUsage(samples, resource: "memory")
        }

        let spec = item["spec"] as? Object ?? [:]
        let state = item["status"] as? Object ?? [:]
        let phase = state["phase"] as? String ?? "Unknown"
        let conditions = state["conditions"] as? [Object] ?? []
        let jobSpec = (spec["jobTemplate"] as? Object)?["spec"] as? Object
        let template = (kind == .cronJobs ? jobSpec : spec)?["template"] as? Object
        if kind.isController || kind == .nodes || kind == .secrets {
            resourceVersion = metadata["resourceVersion"] as? String
        }
        if kind.isController {
            let templateMetadata = template?["metadata"] as? Object
            hasTemplateMetadata = templateMetadata != nil
            hasTemplateAnnotations = templateMetadata?["annotations"] is Object
        }
        let podSpec = kind.isController ? template?["spec"] as? Object : spec
        let parts = podSpec?["containers"] as? [Object] ?? []
        containers = parts.compactMap { $0["name"] as? String }
        let endpoints = kind == .services ? spec["ports"] as? [Object] ?? []
            : parts.flatMap { $0["ports"] as? [Object] ?? [] }
        let tcp = endpoints.filter { ($0["protocol"] as? String ?? "TCP") == "TCP" }
        ports = Set(tcp.compactMap { $0[kind == .services ? "port" : "containerPort"] as? Int }).sorted()

        switch kind {
        case .pods:
            logContainers = containers + ["initContainers", "ephemeralContainers"].flatMap { key in
                (spec[key] as? [Object] ?? []).compactMap { $0["name"] as? String }
            }
            isUnhealthy = Self.health(item, isPod: true) == .unhealthy
            let statuses = state["containerStatuses"] as? [Object] ?? []
            for container in statuses {
                if let name = container["name"] as? String {
                    containerReadiness[name] = container["ready"] as? Bool ?? false
                }
            }
            previousContainers = statuses.compactMap { [containers] status in
                guard let name = status["name"] as? String, containers.contains(name),
                      (status["restartCount"] as? Int ?? 0) > 0 else { return nil }
                return name
            }
            let readyCount = statuses.filter { $0["ready"] as? Bool == true }.count
            ready = "\(readyCount)/\(parts.count)"
            restarts = String(statuses.reduce(0) { $0 + ($1["restartCount"] as? Int ?? 0) })
            node = spec["nodeName"] as? String ?? ""
            qos = state["qosClass"] as? String ?? ""
            let waiting = statuses.compactMap { status -> String? in
                let state = status["state"] as? Object
                return (state?["waiting"] as? Object)?["reason"] as? String
            }.first
            status = metadata["deletionTimestamp"] != nil ? "Terminating" : waiting ?? phase
            detail = "\(ready) ready · \(restarts) restarts"
        case .deployments, .replicaSets, .statefulSets, .daemonSets:
            let daemon = kind == .daemonSets
            let desired = daemon ? state["desiredNumberScheduled"] as? Int ?? 0 : spec["replicas"] as? Int ?? 1
            let ready = state[daemon ? "numberReady" : "readyReplicas"] as? Int ?? 0
            let available = state[daemon ? "numberAvailable" : "availableReplicas"] as? Int
            let updated = state[daemon ? "updatedNumberScheduled" : "updatedReplicas"] as? Int ?? 0
            controllerCounts = [.desired: desired, .ready: ready, .available: available ?? 0]
            if kind != .replicaSets { controllerCounts[.updated] = updated }
            status = "\(ready)/\(desired) ready"
            detail = parts.compactMap { $0["image"] as? String }.joined(separator: ", ")
            let generation = metadata["generation"] as? Int ?? 0
            let observed = state["observedGeneration"] as? Int ?? 0
            let failed = conditions.contains {
                ($0["type"] as? String == "Progressing" && $0["status"] as? String == "False") ||
                ($0["type"] as? String == "ReplicaFailure" && $0["status"] as? String == "True")
            }
            paused = kind == .deployments && spec["paused"] as? Bool == true
            if desired == 0 || paused {
                controllerHealth = .neutral
            } else if observed < generation {
                controllerHealth = .warning
            } else if failed {
                controllerHealth = .failed
            } else {
                controllerHealth = ready < desired || (available ?? ready) < desired ? .warning : .healthy
            }
            if !daemon { desiredReplicas = desired }
            if kind != .replicaSets {
                let update = spec[kind == .deployments ? "strategy" : "updateStrategy"] as? Object
                strategy = update?["type"] as? String ?? "RollingUpdate"
                if kind == .statefulSets && strategy == "RollingUpdate" {
                    partition = (update?["rollingUpdate"] as? Object)?["partition"] as? Int
                }
            }
            if kind == .deployments {
                workloadActions = paused ? [.scale(desired), .resume] : [.restart, .scale(desired), .pause]
            } else if kind == .statefulSets {
                workloadActions = [.restart, .scale(desired)]
            } else if daemon {
                workloadActions = [.restart]
            } else if !owners.contains(where: { $0["controller"] as? Bool == true }) {
                workloadActions = [.scale(desired)]
            }
            trackRollout(state: state, generationPending: generation == 0 || observed < generation, failed: failed,
                         desired: desired, ready: ready, updated: updated, available: available)
        case .jobs:
            let succeeded = state["succeeded"] as? Int ?? 0
            let desired = spec["completions"] as? Int
            let failed = state["failed"] as? Int ?? 0
            controllerCounts = [.succeeded: succeeded, .failed: failed, .active: state["active"] as? Int ?? 0]
            controllerCounts[.desired] = desired
            let flags = conditions.filter { $0["status"] as? String == "True" }.compactMap { $0["type"] as? String }
            paused = spec["suspend"] as? Bool == true
            if flags.contains("Failed") || flags.contains("FailureTarget") {
                status = "Failed"
                controllerHealth = .failed
                if flags.contains("Failed") { workloadActions = [.retry] }
            } else if flags.contains("Complete") {
                status = "Complete"
                controllerHealth = .healthy
            } else if paused {
                status = "Suspended"
                workloadActions = [.resume]
            } else {
                status = "Active"
                controllerHealth = failed > 0 ? .warning : .healthy
                if !flags.contains("SuccessCriteriaMet") { workloadActions = [.pause] }
            }
            detail = desired.map { "\(succeeded)/\($0) completed" } ?? "\(succeeded) completed"
            rollout = "\(status) · \(detail)"
            rolloutFinished = true
        case .cronJobs:
            paused = spec["suspend"] as? Bool == true
            status = paused ? "Suspended" : "Scheduled"
            controllerHealth = paused ? .neutral : .healthy
            workloadActions = [.run, paused ? .resume : .pause]
            rollout = status
            rolloutFinished = true
            controllerCounts[.active] = (state["active"] as? [Object])?.count ?? 0
            lastRun = Self.date(state["lastScheduleTime"] as? String)
            if let lastRun { lastRunText = Self.age(of: lastRun, now: now).0 + " ago" }
            detail = spec["schedule"] as? String ?? ""
        case .services:
            status = spec["type"] as? String ?? "ClusterIP"
            let address = spec["clusterIP"] as? String ?? spec["externalName"] as? String ?? ""
            let portsText = endpoints.compactMap { port -> String? in
                guard let number = port["port"] as? Int else { return nil }
                return "\(number)/\(port["protocol"] as? String ?? "TCP")"
            }
            serviceAddress = address
            servicePorts = portsText.joined(separator: ", ")
            detail = ([address] + portsText).filter { !$0.isEmpty }.joined(separator: " · ")
        case .ingresses:
            status = spec["ingressClassName"] as? String ?? "Ingress"
            detail = (spec["rules"] as? [Object] ?? []).compactMap { $0["host"] as? String }.joined(separator: ", ")
        case .secrets:
            status = item["type"] as? String ?? "Opaque"
            let count = (item["data"] as? Object ?? [:]).count
            detail = count == 1 ? "1 key" : "\(count) keys"
        case .configMaps:
            let count = (item["data"] as? Object ?? [:]).count + (item["binaryData"] as? Object ?? [:]).count
            status = "\(count) keys"
            detail = item["immutable"] as? Bool == true ? "Immutable" : ""
        case .persistentVolumeClaims:
            if let volume = spec["volumeName"] as? String, !volume.isEmpty {
                reference = Owner(kind: .persistentVolumes, name: volume, uid: nil)
            }
            status = phase
            let capacity = state["capacity"] as? Object
            detail = [capacity?["storage"], spec["storageClassName"]].compactMap { $0 as? String }.joined(separator: " · ")
        case .namespaces:
            status = phase
            detail = (spec["finalizers"] as? [String] ?? []).joined(separator: ", ")
        case .persistentVolumes:
            status = phase
            detail = [(spec["capacity"] as? Object)?["storage"], spec["storageClassName"]]
                .compactMap { $0 as? String }.joined(separator: " · ")
        case .storageClasses:
            status = item["reclaimPolicy"] as? String ?? "Delete"
            detail = item["provisioner"] as? String ?? ""
        case .ingressClasses:
            status = "Ingress"
            detail = spec["controller"] as? String ?? ""
        case .networkPolicies:
            status = (spec["policyTypes"] as? [String] ?? []).joined(separator: ", ")
            detail = Self.selectorText(spec["podSelector"])
        case .endpointSlices:
            status = item["addressType"] as? String ?? ""
            let count = (item["endpoints"] as? [Object] ?? []).count
            detail = "\(labels["kubernetes.io/service-name"] ?? "") · \(count) endpoints"
        case .horizontalPodAutoscalers:
            status = "\(state["currentReplicas"] ?? 0) / \(state["desiredReplicas"] ?? 0) replicas"
            let target = spec["scaleTargetRef"] as? Object
            if let name = target?["name"] as? String, !name.isEmpty,
               let kind = [KubernetesKind.deployments, .statefulSets, .replicaSets].first(where: {
                   $0.singularTitle == target?["kind"] as? String
               }), target?["apiVersion"] as? String == "apps/v1" {
                reference = Owner(kind: kind, name: name, uid: nil)
            }
            detail = [target?["kind"], target?["name"]].compactMap { $0 as? String }.joined(separator: "/")
        case .podDisruptionBudgets:
            status = "\(state["disruptionsAllowed"] ?? 0) allowed"
            detail = Self.selectorText(spec["selector"])
        case .resourceQuotas:
            status = "\((spec["hard"] as? Object ?? [:]).count) limits"
            detail = Self.keyValues(state["used"])
        case .limitRanges:
            let limits = spec["limits"] as? [Object] ?? []
            status = "\(limits.count) limits"
            detail = limits.compactMap { $0["type"] as? String }.joined(separator: ", ")
        case .priorityClasses:
            status = "Priority \(item["value"] ?? 0)"
            detail = item["description"] as? String ?? ""
        case .serviceAccounts:
            status = item["automountServiceAccountToken"] as? Bool == false ? "Disabled" : "Auto"
            detail = "\((item["imagePullSecrets"] as? [Object] ?? []).count) image pull secrets"
        case .roles, .clusterRoles:
            status = "\((item["rules"] as? [Object] ?? []).count) rules"
            detail = (item["rules"] as? [Object] ?? []).flatMap { $0["resources"] as? [String] ?? [] }
                .joined(separator: ", ")
        case .roleBindings, .clusterRoleBindings:
            status = "\((item["subjects"] as? [Object] ?? []).count) subjects"
            let role = item["roleRef"] as? Object
            if let name = role?["name"] as? String, !name.isEmpty {
                if role?["kind"] as? String == "ClusterRole" {
                    reference = Owner(kind: .clusterRoles, name: name, uid: nil)
                } else if kind == .roleBindings, role?["kind"] as? String == "Role" {
                    reference = Owner(kind: .roles, name: name, uid: nil)
                }
            }
            detail = [role?["kind"], role?["name"]].compactMap { $0 as? String }.joined(separator: "/")
        case .nodes:
            unschedulable = spec["unschedulable"] as? Bool == true
            nodeDetails = NodeDetails(metadata: metadata, state: state)
            let prefix = "node-role.kubernetes.io/"
            roles = labels.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.sorted()
            if let role = labels["kubernetes.io/role"], !role.isEmpty, !roles.contains(role) { roles.append(role) }
            taints = (spec["taints"] as? [Object] ?? []).compactMap { taint in
                guard let key = taint["key"] as? String else { return nil }
                let value = taint["value"] as? String ?? ""
                let effect = taint["effect"] as? String ?? ""
                return key + (value.isEmpty ? "" : "=" + value) + " · " + effect
            }
            let sample = usage["/" + name]
            let sampleUID = (sample?["metadata"] as? Object)?["uid"] as? String
            let samples = (sampleUID ?? uid) == uid ? sample?["usage"] as? Object ?? [:] : [:]
            let available = state["allocatable"] as? Object ?? [:]
            for (column, key) in [(KubernetesColumn.cpu, "cpu"), (.memory, "memory"), (.disk, "ephemeral-storage")] {
                if let raw = samples[key] as? String, let used = Self.quantity(raw),
                   let limit = available[key] as? String, let total = Self.quantity(limit), total > 0 {
                    nodeUsage[column] = used / total
                }
            }
            warning = nodeDetails?.conditions.filter {
                $0.value == "Unknown" || ($0.label != "Ready" && $0.value == "True")
            }.map(\.label).joined(separator: ", ")
            isUnhealthy = Self.health(item, isPod: false) == .unhealthy
            if warning?.isEmpty == true { warning = isUnhealthy ? "NotReady" : nil }
            status = (isUnhealthy ? "NotReady" : "Ready") + (unschedulable ? ", SchedulingDisabled" : "")
            detail = (state["nodeInfo"] as? Object)?["kubeletVersion"] as? String ?? ""
        case .events:
            status = item["type"] as? String ?? "Event"
            let object = item["involvedObject"] as? Object
            if object?["kind"] as? String == "Pod", let name = object?["name"] as? String,
               let uid = object?["uid"] as? String, !uid.isEmpty,
               let targetNamespace = object?["namespace"] as? String ?? metadata["namespace"] as? String,
               !targetNamespace.isEmpty {
                podTarget = PodTarget(namespace: targetNamespace, name: name, uid: uid)
            }
            detail = [object?["name"], item["reason"], item["message"]].compactMap { $0 as? String }.joined(separator: " · ")
        }
        if deleting { workloadActions = [] }
        if kind != .pods {
            populateDetails(item: item, spec: spec, state: state)
        }
    }

    private mutating func trackRollout(state: Object, generationPending: Bool, failed: Bool,
                                       desired: Int, ready: Int, updated: Int, available: Int?) {
        let counts = kind == .replicaSets ? status : "\(updated)/\(desired) updated · \(status)"
        rolloutFinished = true
        if paused {
            rollout = "Paused · " + counts
        } else if generationPending {
            // Counts and failure conditions may still describe the previous revision.
            rollout = "Waiting for controller · " + counts
            rolloutFinished = false
        } else if failed {
            rollout = "Failed · " + counts
        } else {
            let total = state[kind == .daemonSets ? "currentNumberScheduled" : "replicas"] as? Int ?? 0
            let availableCount = available ?? (kind == .statefulSets ? ready : 0)
            let settled = total == desired && ready == desired && availableCount == desired &&
                (state["numberMisscheduled"] as? Int ?? 0) == 0
            let retained = min(desired, max(0, partition ?? 0))
            let differentRevisions = kind == .statefulSets && retained == 0 && desired > 0 &&
                state["currentRevision"] as? String != state["updateRevision"] as? String
            if strategy == "OnDelete", total == desired, updated < desired || differentRevisions {
                rollout = "OnDelete · Waiting for manual pod replacement · " + counts
            } else if !settled || differentRevisions || (kind != .replicaSets && updated < desired - retained) {
                rollout = "In progress · " + counts
                rolloutFinished = false
            } else if retained > 0 {
                rollout = "Partition \(retained) reached · " + counts
            } else {
                rollout = "Complete · " + counts
            }
        }
    }

    private static func keyValues(_ value: Any?) -> String {
        let pairs = value as? Object ?? [:]
        return pairs.keys.sorted().map { "\($0)=\(pairs[$0] ?? "")" }.joined(separator: ", ")
    }

    private static func selectorText(_ value: Any?) -> String {
        guard let selector = value as? Object else { return "None" }
        if selector.isEmpty { return "All pods" }
        let labels = keyValues(selector["matchLabels"])
        return selector["matchExpressions"] == nil ? labels : [labels, "Expressions"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private mutating func populateDetails(item: Object, spec: Object, state: Object) {
        func add(_ label: String, _ value: Any?) {
            guard let value else { return }
            let text = String(describing: value)
            if !text.isEmpty { details.append(.init(label: label, value: text)) }
        }
        switch kind {
        case .deployments, .replicaSets, .daemonSets, .statefulSets:
            let template = ((spec["template"] as? Object)?["spec"] as? Object) ?? [:]
            let selector = spec["selector"] as? Object ?? [:]
            add("Selector", Self.keyValues(selector["matchLabels"]))
            add("Node selector", Self.keyValues(template["nodeSelector"]))
            let images = ["containers", "initContainers"].flatMap { template[$0] as? [Object] ?? [] }
            add("Images", images.compactMap { $0["image"] as? String }.joined(separator: "\n"))
            let tolerations = (template["tolerations"] as? [Object] ?? []).map { Self.keyValues($0) }
            if !tolerations.isEmpty { schedulingRules["Tolerations"] = tolerations }
            let affinity = (template["affinity"] as? Object)?["nodeAffinity"] as? Object ?? [:]
            let required = affinity["requiredDuringSchedulingIgnoredDuringExecution"] as? Object
            let terms = required?["nodeSelectorTerms"] as? [Object] ?? []
            let preferred = affinity["preferredDuringSchedulingIgnoredDuringExecution"] as? [Object] ?? []
            let rules = terms.map { ("Required", $0) } + preferred.map { ("Preferred", $0["preference"] as? Object ?? [:]) }
            if !rules.isEmpty {
                schedulingRules["Node affinities"] = rules.map { title, term in
                    let expressions = (term["matchExpressions"] as? [Object] ?? []) + (term["matchFields"] as? [Object] ?? [])
                    return title + " · " + expressions.map { Self.keyValues($0) }.joined(separator: " · ")
                }
            }
            add("Desired", spec["replicas"] ?? state["desiredNumberScheduled"])
            add("Ready", state["readyReplicas"] ?? state["numberReady"])
            add("Available", state["availableReplicas"] ?? state["numberAvailable"])
            add("Updated", state["updatedReplicas"] ?? state["updatedNumberScheduled"])
            add("Unavailable", state["unavailableReplicas"] ?? state["numberUnavailable"])
            add("Strategy", (spec["strategy"] as? Object ?? spec["updateStrategy"] as? Object)?["type"])
            if kind == .deployments {
                add("Generation", (item["metadata"] as? Object)?["generation"])
                add("Observed generation", state["observedGeneration"])
                add("Total replicas", state["replicas"])
                if spec["paused"] as? Bool == true { add("Paused", "Yes") }
            }
            for condition in state["conditions"] as? [Object] ?? [] {
                let fields = ["type", "status", "reason", "lastTransitionTime"]
                add("Condition", fields.compactMap { condition[$0] as? String }.joined(separator: " · "))
            }
        case .services:
            add("Cluster IP", spec["clusterIP"])
            add("External name", spec["externalName"])
            for port in spec["ports"] as? [Object] ?? [] {
                guard let number = port["port"] as? Int else { continue }
                let target = port["targetPort"].map { String(describing: $0) } ?? String(number)
                add(port["name"] as? String ?? "Port", "\(number)/\(port["protocol"] as? String ?? "TCP") → \(target)")
                add("Node port", port["nodePort"])
            }
        case .jobs:
            add("Active", state["active"])
            add("Succeeded", state["succeeded"])
            add("Failed", state["failed"])
            add("Parallelism", spec["parallelism"])
            add("Started", state["startTime"])
            add("Completed", state["completionTime"])
        case .cronJobs:
            add("Schedule", spec["schedule"])
            add("Time zone", spec["timeZone"])
            add("Concurrency", spec["concurrencyPolicy"])
            add("Last run", state["lastScheduleTime"])
            add("Last success", state["lastSuccessfulTime"])
        case .nodes:
            let info = state["nodeInfo"] as? Object ?? [:]
            for address in state["addresses"] as? [Object] ?? [] {
                add(address["type"] as? String ?? "Address", address["address"])
            }
            let addressCount = details.count
            add("OS", [info["operatingSystem"], info["architecture"]].compactMap { $0 as? String }.joined(separator: " · "))
            add("OS image", info["osImage"])
            add("Kernel version", info["kernelVersion"])
            add("Container runtime", info["containerRuntimeVersion"])
            add("Kubelet version", info["kubeletVersion"])
            let systemEnd = details.count
            add("Roles", roles.joined(separator: ", "))
            add("Taints", taints.joined(separator: "\n"))
            let sections = [("Addresses", details.prefix(addressCount)),
                            ("System", details[addressCount..<systemEnd]),
                            ("Scheduling", details.dropFirst(systemEnd))]
            nodeSections = sections.compactMap { title, rows in
                rows.isEmpty ? nil : .init(id: title, title: title, rows: Array(rows))
            }
        case .ingresses:
            add("Class", spec["ingressClassName"])
            func addBackend(_ backend: Object?, path: String) {
                if let service = backend?["service"] as? Object, let name = service["name"] as? String, !name.isEmpty,
                   let port = service["port"] as? Object,
                   let value = port["name"] as? String ?? (port["number"] as? Int).map(String.init), !value.isEmpty {
                    backends.append(Backend(name: name, port: value, path: path))
                } else if let resource = backend?["resource"] as? Object,
                          let kind = resource["kind"] as? String, let name = resource["name"] as? String {
                    add(path, "\(kind)/\(name)")
                }
            }
            addBackend(spec["defaultBackend"] as? Object, path: "Default")
            for rule in spec["rules"] as? [Object] ?? [] {
                let host = rule["host"] as? String ?? ""
                let paths = (rule["http"] as? Object)?["paths"] as? [Object] ?? []
                for path in paths {
                    let route = path["path"] as? String ?? ""
                    addBackend(path["backend"] as? Object, path: host + (route.isEmpty ? "/" : route))
                }
            }
        case .secrets:
            add("Type", status)
            add("Keys", (item["data"] as? Object ?? [:]).count)
            add("Immutable", item["immutable"] as? Bool == true ? "Yes" : "No")
        case .configMaps:
            add("Keys", (item["data"] as? Object)?.keys.sorted().joined(separator: ", "))
            add("Binary keys", (item["binaryData"] as? Object)?.keys.sorted().joined(separator: ", "))
        case .persistentVolumeClaims:
            add("Volume", spec["volumeName"])
            add("Storage class", spec["storageClassName"])
            add("Access modes", (spec["accessModes"] as? [String])?.joined(separator: ", "))
            add("Requested", ((spec["resources"] as? Object)?["requests"] as? Object)?["storage"])
        case .namespaces:
            for condition in state["conditions"] as? [Object] ?? [] {
                add(condition["type"] as? String ?? "Condition", condition["message"] ?? condition["status"])
            }
        case .persistentVolumes:
            let claim = spec["claimRef"] as? Object
            add("Claim", [claim?["namespace"], claim?["name"]].compactMap { $0 as? String }.joined(separator: "/"))
            add("Storage class", spec["storageClassName"])
            add("Reclaim policy", spec["persistentVolumeReclaimPolicy"])
            add("Access modes", (spec["accessModes"] as? [String])?.joined(separator: ", "))
            add("Volume mode", spec["volumeMode"])
        case .storageClasses:
            add("Binding mode", item["volumeBindingMode"])
            add("Allow expansion", item["allowVolumeExpansion"])
            add("Parameters", Self.keyValues(item["parameters"]))
        case .ingressClasses:
            add("Controller", spec["controller"])
            add("Parameters", Self.keyValues(spec["parameters"]))
        case .networkPolicies:
            add("Pod selector", detail)
            add("Ingress rules", (spec["ingress"] as? [Object])?.count)
            add("Egress rules", (spec["egress"] as? [Object])?.count)
        case .endpointSlices:
            for endpoint in item["endpoints"] as? [Object] ?? [] {
                let target = endpoint["targetRef"] as? Object
                let ready = (endpoint["conditions"] as? Object)?["ready"] as? Bool
                let addresses = (endpoint["addresses"] as? [String] ?? []).joined(separator: ", ")
                add(target?["name"] as? String ?? "Endpoint", addresses + (ready == false ? " · Not ready" : ""))
            }
        case .horizontalPodAutoscalers:
            add("Minimum", spec["minReplicas"] ?? 1)
            add("Maximum", spec["maxReplicas"])
            add("Last scale", state["lastScaleTime"])
            for metric in spec["metrics"] as? [Object] ?? [] {
                guard let type = metric["type"] as? String else { continue }
                let resource = metric[type.prefix(1).lowercased() + type.dropFirst()] as? Object
                add(resource?["name"] as? String ?? type, Self.keyValues(resource?["target"]))
            }
        case .podDisruptionBudgets:
            add("Minimum available", spec["minAvailable"])
            add("Maximum unavailable", spec["maxUnavailable"])
            add("Healthy", state["currentHealthy"])
            add("Required", state["desiredHealthy"])
        case .resourceQuotas:
            let used = state["used"] as? Object ?? [:]
            let hard = spec["hard"] as? Object ?? [:]
            for key in hard.keys.sorted() { add(key, "\(used[key] ?? "—") / \(hard[key] ?? "—")") }
        case .limitRanges:
            for limit in spec["limits"] as? [Object] ?? [] {
                for key in ["min", "max", "default", "defaultRequest", "maxLimitRequestRatio"] {
                    add("\(limit["type"] ?? "") · \(key)", Self.keyValues(limit[key]))
                }
            }
        case .priorityClasses:
            add("Global default", item["globalDefault"])
            add("Preemption", item["preemptionPolicy"])
        case .serviceAccounts:
            add("Automount token", item["automountServiceAccountToken"])
            add("Image pull secrets", (item["imagePullSecrets"] as? [Object] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", "))
        case .roles, .clusterRoles:
            for rule in item["rules"] as? [Object] ?? [] {
                let verbs = (rule["verbs"] as? [String] ?? []).joined(separator: ", ")
                let targets = (rule["resources"] as? [String] ?? []) + (rule["nonResourceURLs"] as? [String] ?? [])
                add(verbs, targets.joined(separator: ", "))
                add("API groups", (rule["apiGroups"] as? [String])?.joined(separator: ", "))
                add("Resource names", (rule["resourceNames"] as? [String])?.joined(separator: ", "))
            }
        case .roleBindings, .clusterRoleBindings:
            for subject in item["subjects"] as? [Object] ?? [] {
                add(subject["kind"] as? String ?? "Subject", [subject["namespace"], subject["name"]]
                    .compactMap { $0 as? String }.joined(separator: "/"))
            }
        case .events:
            add("Reason", item["reason"])
            add("Message", item["message"])
            add("Count", item["count"])
            add("Last seen", Self.eventTime(item))
            add("Source", (item["source"] as? Object)?["component"])
        case .pods:
            break
        }
    }

    // Metrics Server commonly reports CPU in nanocores and memory in KiB.
    // Sum before rounding and leave incomplete samples blank instead of claiming zero usage.
    private static func totalUsage(_ containers: [Object], resource: String) -> String {
        guard !containers.isEmpty else { return "" }
        var total = 0.0
        for container in containers {
            guard let usage = container["usage"] as? Object, let raw = usage[resource] as? String else { return "" }
            guard let value = quantity(raw) else { return "" }
            total += value
        }
        let value = resource == "cpu" ? total * 1000 : total / 1048576
        guard value.isFinite else { return "" }
        let display = value > 0 && value < 0.01 ? "<0.01" :
            value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...2)))
        return display + (resource == "cpu" ? "m" : "Mi")
    }

    static func quantity(_ raw: String) -> Double? {
        let suffix = raw.reversed().prefix(while: \.isLetter).reversed()
        guard let number = Double(raw.dropLast(suffix.count)), number >= 0 else { return nil }
        let scale: Double
        switch String(suffix) {
        case "n": scale = 1e-9
        case "u": scale = 1e-6
        case "m": scale = 1e-3
        case "": scale = 1
        case "k": scale = 1e3
        case "M": scale = 1e6
        case "G": scale = 1e9
        case "T": scale = 1e12
        case "Ki": scale = 1024
        case "Mi": scale = 1048576
        case "Gi": scale = 1073741824
        case "Ti": scale = 1099511627776
        default: return nil
        }
        let value = number * scale
        return value.isFinite ? value : nil
    }

    static func date(_ timestamp: String?) -> Date? {
        guard let timestamp else { return nil }
        return (try? Date(timestamp, strategy: .iso8601))
            ?? (try? Date(timestamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    private static func age(of date: Date?, now: Date) -> (String, Int?) {
        guard let date else { return ("—", nil) }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case 0..<60: return ("\(seconds)s", seconds)
        case 60..<3600: return ("\(seconds / 60)m", seconds)
        case 3600..<86400: return ("\(seconds / 3600)h", seconds)
        default: return ("\(seconds / 86400)d", seconds)
        }
    }
}

extension KubernetesResource {
    private var hasVersionedIdentity: Bool {
        uid?.isEmpty == false && resourceVersion?.isEmpty == false && !deleting
    }

    private func patchPreconditions() throws -> [Object] {
        guard let uid, !uid.isEmpty, let resourceVersion, !resourceVersion.isEmpty else {
            throw KubernetesError.invalidTarget
        }
        // JSON Patch tests and the write run atomically, including if the name was reused.
        return [
            ["op": "test", "path": "/metadata/uid", "value": uid],
            ["op": "test", "path": "/metadata/resourceVersion", "value": resourceVersion]
        ]
    }

    var canManageNode: Bool { kind == .nodes && namespace.isEmpty && hasVersionedIdentity }

    func cordonPatch(_ cordoned: Bool) throws -> Data {
        guard canManageNode, cordoned != unschedulable else { throw KubernetesError.invalidTarget }
        var patch = try patchPreconditions()
        patch.append(["op": "add", "path": "/spec/unschedulable", "value": cordoned])
        return try JSONSerialization.data(withJSONObject: patch, options: [.withoutEscapingSlashes])
    }

    func nodeResponse(_ data: Data, cordoned: Bool) throws -> KubernetesResource {
        guard canManageNode else { throw KubernetesError.invalidTarget }
        let node = try KubernetesResource(verifiedItem(data), kind: kind, now: Date(), usage: [:])
        guard node.canManageNode, node.unschedulable == cordoned else { throw KubernetesError.updateRejected }
        return node
    }

    func workloadPatch(_ action: WorkloadAction) throws -> String {
        var patch = try patchPreconditions()
        switch action {
        case .scale(let replicas):
            guard let desiredReplicas, workloadActions.contains(.scale(desiredReplicas)),
                  replicas >= 0, Int32(exactly: replicas) != nil else { throw KubernetesError.invalidTarget }
            patch.append(["op": "add", "path": "/spec/replicas", "value": replicas])
        case .pause, .resume:
            guard workloadActions.contains(action) else { throw KubernetesError.invalidTarget }
            let path = kind == .deployments ? "/spec/paused" : "/spec/suspend"
            patch.append(["op": "add", "path": path, "value": action == .pause])
        case .restart:
            if kind == .deployments && paused { throw KubernetesError.pausedDeployment }
            guard workloadActions.contains(action) else { throw KubernetesError.invalidTarget }
            let annotations = "/spec/template/metadata/annotations"
            if !hasTemplateMetadata {
                patch.append(["op": "add", "path": "/spec/template/metadata", "value": Object()])
            }
            if !hasTemplateAnnotations {
                patch.append(["op": "add", "path": annotations, "value": Object()])
            }
            let timestamp = Date().ISO8601Format(.init(includingFractionalSeconds: true))
            patch.append(["op": "add", "path": annotations + "/kubectl.kubernetes.io~1restartedAt", "value": timestamp])
        case .run, .retry:
            throw KubernetesError.invalidTarget
        }
        // kubectl parses the patch as YAML before sending JSON to the API.
        let data = try JSONSerialization.data(withJSONObject: patch, options: [.withoutEscapingSlashes])
        guard data.count <= 16 * 1024 else { throw KubernetesError.tooLarge }
        return String(decoding: data, as: UTF8.self)
    }

    private func verifiedItem(_ data: Data) throws -> Object {
        let version = kind.api == "/api/v1" ? "v1" : String(kind.api.dropFirst("/apis/".count))
        guard let uid, !uid.isEmpty,
              let item = try? JSONSerialization.jsonObject(with: data) as? Object,
              item["kind"] as? String == kind.singularTitle,
              item["apiVersion"] as? String == version,
              let metadata = item["metadata"] as? Object, metadata["name"] as? String == name,
              (metadata["namespace"] as? String ?? "") == namespace, let currentUID = metadata["uid"] as? String,
              !currentUID.isEmpty else { throw KubernetesError.invalidResponse }
        guard currentUID == uid else { throw KubernetesError.replacedResource }
        return item
    }

    func workloadResponse(_ data: Data) throws -> KubernetesResource {
        guard kind.isController else { throw KubernetesError.invalidTarget }
        return try KubernetesResource(verifiedItem(data), kind: kind, now: Date(), usage: [:])
    }

    func canRollback(to replicaSet: KubernetesResource) -> Bool {
        guard kind == .deployments, !paused, hasVersionedIdentity, !namespace.isEmpty,
              replicaSet.kind == .replicaSets, replicaSet.hasVersionedIdentity,
              replicaSet.namespace == namespace, replicaSet.owner == ownerReference,
              let revision, let target = replicaSet.revision else { return false }
        return target > 0 && target < revision
    }

    private func checkedTemplate(_ data: Data) throws -> Object {
        let item = try verifiedItem(data)
        let fresh = try KubernetesResource(item, kind: kind, now: Date(), usage: [:])
        guard fresh.hasVersionedIdentity, resourceVersion == fresh.resourceVersion,
              revision == fresh.revision, owner == fresh.owner, paused == fresh.paused else {
            throw KubernetesError.updateRejected
        }
        guard let spec = item["spec"] as? Object, var template = spec["template"] as? Object,
              let pod = template["spec"] as? Object, let containers = pod["containers"] as? [Object],
              !containers.isEmpty else { throw KubernetesError.invalidResponse }
        // The Deployment controller computes this label for each new ReplicaSet.
        if kind == .replicaSets, var metadata = template["metadata"] as? Object,
           var labels = metadata["labels"] as? Object {
            labels.removeValue(forKey: "pod-template-hash")
            metadata["labels"] = labels
            template["metadata"] = metadata
        }
        return template
    }

    func rollbackComparison(current: Data, to replicaSet: KubernetesResource, source: Data) throws
        -> (current: String, target: String) {
        guard canRollback(to: replicaSet) else { throw KubernetesError.invalidTarget }
        let before = try checkedTemplate(current)
        let after = try replicaSet.checkedTemplate(source)
        var currentYAML = "", targetYAML = ""
        try Self.writeYAML(before, depth: 0, masked: true, to: &currentYAML)
        try Self.writeYAML(after, depth: 0, masked: true, to: &targetYAML, comparing: before)
        return (currentYAML, targetYAML)
    }

    func rollbackPatch(to replicaSet: KubernetesResource, source: Data) throws -> Data {
        guard canRollback(to: replicaSet) else { throw KubernetesError.invalidTarget }
        let template = try replicaSet.checkedTemplate(source)
        var patch = try patchPreconditions()
        patch.append(["op": "replace", "path": "/spec/template", "value": template])
        let data = try JSONSerialization.data(withJSONObject: patch, options: [.withoutEscapingSlashes])
        guard data.count <= 4 * 1024 * 1024 else { throw KubernetesError.tooLarge }
        return data
    }

    func jobRequest(_ action: WorkloadAction, source: Data) throws -> (name: String, data: Data) {
        guard action == .run || action == .retry, workloadActions.contains(action),
              let resourceVersion, !resourceVersion.isEmpty else { throw KubernetesError.invalidTarget }
        let item = try verifiedItem(source)
        // A create cannot atomically test a different object. Clone only the confirmed source revision.
        guard (item["metadata"] as? Object)?["resourceVersion"] as? String == resourceVersion else {
            throw KubernetesError.updateRejected
        }
        let base = action == .run ? (item["spec"] as? Object)?["jobTemplate"] as? Object : item
        guard var spec = base?["spec"] as? Object, var template = spec["template"] as? Object,
              template["spec"] is Object else { throw KubernetesError.invalidResponse }

        // Server-generated selectors and labels belong to the previous Job's pods.
        func copiedMetadata(_ raw: Any?) -> Object {
            let source = raw as? Object
            var result: Object = [:]
            if var labels = source?["labels"] as? Object {
                for key in ["controller-uid", "job-name", "batch.kubernetes.io/controller-uid", "batch.kubernetes.io/job-name"] {
                    labels.removeValue(forKey: key)
                }
                result["labels"] = labels
            }
            if var annotations = source?["annotations"] as? Object {
                annotations.removeValue(forKey: "kubectl.kubernetes.io/last-applied-configuration")
                result["annotations"] = annotations
            }
            return result
        }
        spec.removeValue(forKey: "selector")
        spec.removeValue(forKey: "manualSelector")
        spec["suspend"] = false
        template["metadata"] = copiedMetadata(template["metadata"])
        spec["template"] = template

        var metadata = copiedMetadata(base?["metadata"])
        let suffix = (action == .run ? "-manual-" : "-retry-") + UUID().uuidString.prefix(8).lowercased()
        let jobName = String(name.prefix(63 - suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "-.")) + suffix
        metadata["name"] = jobName
        metadata["namespace"] = namespace
        if action == .run {
            var annotations = metadata["annotations"] as? Object ?? [:]
            annotations["cronjob.kubernetes.io/instantiate"] = "manual"
            metadata["annotations"] = annotations
            metadata["ownerReferences"] = [["apiVersion": "batch/v1", "kind": "CronJob", "name": name,
                                            "uid": id, "controller": true] as Object]
        }
        let job: Object = ["kind": "Job", "apiVersion": "batch/v1", "metadata": metadata, "spec": spec]
        let data = try JSONSerialization.data(withJSONObject: job)
        guard data.count <= 4 * 1024 * 1024 else { throw KubernetesError.tooLarge }
        return (jobName, data)
    }

    func createdJob(_ data: Data, expectedName: String) throws -> KubernetesResource {
        guard let item = try? JSONSerialization.jsonObject(with: data) as? Object,
              item["kind"] as? String == "Job", item["apiVersion"] as? String == "batch/v1",
              let metadata = item["metadata"] as? Object, metadata["name"] as? String == expectedName,
              metadata["namespace"] as? String == namespace, let uid = metadata["uid"] as? String,
              !uid.isEmpty, uid != id else { throw KubernetesError.invalidResponse }
        return try KubernetesResource(item, kind: .jobs, now: Date(), usage: [:])
    }

    func validateTargetIdentity(_ data: Data) throws {
        _ = try targetObject(data)
    }

    private func targetObject(_ data: Data) throws -> Object {
        guard let uid, !uid.isEmpty,
              let item = try JSONSerialization.jsonObject(with: data) as? Object,
              let metadata = item["metadata"] as? Object,
              metadata["namespace"] as? String == namespace, metadata["name"] as? String == name,
              let actual = metadata["uid"] as? String, !actual.isEmpty else { throw KubernetesError.invalidResponse }
        guard actual == uid else { throw kind == .pods ? KubernetesError.replacedPod : KubernetesError.replacedResource }
        return item
    }

    @discardableResult
    func validateLogIdentity(_ data: Data, container: String? = nil) throws -> Bool {
        guard kind == .pods else { throw KubernetesError.invalidResponse }
        let item = try targetObject(data)
        let state = item["status"] as? Object
        let phase = state?["phase"] as? String
        if phase == "Failed" || phase == "Succeeded" { return true }
        let spec = item["spec"] as? Object
        if phase == "Pending", (spec?["nodeName"] as? String ?? "").isEmpty {
            throw KubernetesError.podUnscheduled
        }
        guard let container else { return false }
        for key in ["containerStatuses", "initContainerStatuses", "ephemeralContainerStatuses"] {
            let entries = state?[key] as? [Object] ?? []
            guard let entry = entries.first(where: { $0["name"] as? String == container }),
                  let current = entry["state"] as? Object else { continue }
            if current["waiting"] != nil, (entry["restartCount"] as? Int ?? 0) == 0 {
                throw KubernetesError.containerWaiting
            }
            guard let terminated = current["terminated"] as? Object else { continue }
            if key == "ephemeralContainerStatuses" { return true }
            let specs = spec?[key == "initContainerStatuses" ? "initContainers" : "containers"] as? [Object]
            let target = specs?.first { $0["name"] as? String == container }
            let policy = target?["restartPolicy"] as? String ?? spec?["restartPolicy"] as? String
            return policy == "Never" || (policy == "OnFailure" && terminated["exitCode"] as? Int == 0)
        }
        return false
    }

    var canDeletePod: Bool {
        kind == .pods && status != "Terminating" && uid?.isEmpty == false
    }

    func podDeletionOptions() throws -> Data {
        guard canDeletePod, let uid else { throw KubernetesError.invalidTarget }
        return try JSONSerialization.data(withJSONObject: [
            "apiVersion": "v1", "kind": "DeleteOptions", "preconditions": ["uid": uid]
        ] as Object)
    }

    func secretValues(_ data: Data) throws -> [String: String] {
        guard kind == .secrets else { throw KubernetesError.invalidTarget }
        guard let item = try JSONSerialization.jsonObject(with: data) as? Object,
              item["kind"] as? String == "Secret", item["apiVersion"] as? String == "v1",
              let metadata = item["metadata"] as? Object,
              metadata["name"] as? String == name, metadata["namespace"] as? String == namespace,
              let uid = metadata["uid"] as? String else { throw KubernetesError.invalidResponse }
        guard uid == id else { throw KubernetesError.replacedResource }
        guard let payload = item["data"] else { return [:] }
        guard let values = payload as? [String: String] else { throw KubernetesError.invalidResponse }
        return values
    }

    struct Manifest: Sendable {
        let preview: String
        let editable: String?
        let version: String?
    }

    func manifest(_ data: Data) throws -> Manifest {
        guard kind != .secrets else { throw KubernetesError.invalidTarget }
        guard data.count <= 4 * 1024 * 1024 else { throw KubernetesError.tooLarge }
        guard let item = try? JSONSerialization.jsonObject(with: data) as? Object,
              item["kind"] as? String == kind.singularTitle,
              let metadata = item["metadata"] as? Object, metadata["name"] as? String == name,
              (metadata["namespace"] as? String ?? "") == namespace,
              let uid = metadata["uid"] as? String, !uid.isEmpty else { throw KubernetesError.invalidResponse }
        guard uid == id else { throw KubernetesError.replacedResource }
        let version = metadata["resourceVersion"] as? String
        var preview = ""
        try Self.writeYAML(item, depth: 0, masked: true, to: &preview)
        guard let version, !version.isEmpty, kind != .events else {
            return Manifest(preview: preview, editable: nil, version: nil)
        }
        var editableItem = item
        var editableMetadata = metadata
        editableMetadata.removeValue(forKey: "managedFields")
        editableItem["metadata"] = editableMetadata
        var editable = ""
        try Self.writeYAML(editableItem, depth: 0, masked: false, to: &editable)
        return Manifest(preview: preview, editable: editable, version: version)
    }

    func manifestUpdate(_ data: Data, version: String) throws -> Data {
        guard data.count <= 4 * 1024 * 1024 else { throw KubernetesError.tooLarge }
        let apiVersion = kind.api == "/api/v1" ? "v1" : String(kind.api.dropFirst("/apis/".count))
        guard kind != .events, kind != .secrets, let uid, !uid.isEmpty, !version.isEmpty,
              var item = try? JSONSerialization.jsonObject(with: data) as? Object,
              item["kind"] as? String == kind.singularTitle, item["apiVersion"] as? String == apiVersion,
              var metadata = item["metadata"] as? Object, metadata["name"] as? String == name,
              (metadata["namespace"] as? String ?? "") == namespace, metadata["uid"] as? String == uid,
              metadata["resourceVersion"] as? String == version else { throw KubernetesError.manifestIdentity }
        metadata.removeValue(forKey: "managedFields")
        item["metadata"] = metadata
        item.removeValue(forKey: "status")
        return try JSONSerialization.data(withJSONObject: item)
    }

    // Read JSON via get --raw so masking happens structurally, before any text reaches the UI.
    // This also covers nested job templates, probes, init containers and last-applied manifests.
    private static let maskedFields: Set<String> = [
        "annotations", "data", "binaryData", "stringData", "value", "command", "args", "httpHeaders",
        "message", "password", "token", "authorization", "client-key-data", "options"
    ]

    private static func writeYAML(_ value: Any, depth: Int, masked: Bool, to output: inout String,
                                  comparing original: Any? = nil) throws {
        guard depth <= 64, output.utf8.count <= 8 * 1024 * 1024 else { throw KubernetesError.tooLarge }
        let indent = String(repeating: "  ", count: depth)
        if let object = value as? Object, !object.isEmpty {
            if depth > 0 { output += "\n" }
            let first = depth == 0 ? ["apiVersion", "kind", "metadata"].filter { object[$0] != nil } : []
            for key in first + object.keys.filter({ !first.contains($0) }).sorted() {
                guard let entry = object[key] else { continue }
                let previous = (original as? Object)?[key]
                output += indent + (try yamlScalar(key)) + ":"
                if masked && (maskedFields.contains(key) || key == "managedFields") {
                    if let previous, (entry as? NSObject)?.isEqual(previous) == false {
                        output += " \"<redacted — changed>\"\n"
                    } else {
                        output += " \"<redacted>\"\n"
                    }
                } else {
                    try writeYAML(entry, depth: depth + 1, masked: masked, to: &output, comparing: previous)
                }
            }
        } else if let entries = value as? [Any], !entries.isEmpty {
            output += "\n"
            let previous = original as? [Any] ?? []
            for (index, entry) in entries.enumerated() {
                output += indent + "-"
                try writeYAML(entry, depth: depth + 1, masked: masked, to: &output,
                              comparing: index < previous.count ? previous[index] : nil)
            }
        } else {
            output += " " + (try yamlScalar(value)) + "\n"
        }
    }

    // JSON quoting preserves ambiguous scalars such as "true", numeric strings and multiline text.
    private static func yamlScalar(_ value: Any) throws -> String {
        if let string = value as? String, string.wholeMatch(of: /[a-zA-Z_][a-zA-Z0-9_.\/-]*/) != nil,
           !["y", "n", "yes", "no", "true", "false", "on", "off", "null"].contains(string.lowercased()) {
            return string
        }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

struct KubernetesDrainPlan: Hashable, Sendable {
    struct Target: Hashable, Sendable {
        let namespace: String
        let name: String
        let uid: String
        let version: String
        var label: String { "\(namespace)/\(name)" }

        func evictionRequest(dryRun: Bool = false) throws -> Data {
            var options: [String: Any] = ["preconditions": ["uid": uid, "resourceVersion": version]]
            if dryRun { options["dryRun"] = ["All"] }
            return try JSONSerialization.data(withJSONObject: [
                "apiVersion": "policy/v1", "kind": "Eviction",
                "metadata": ["namespace": namespace, "name": name],
                "deleteOptions": options
            ] as [String: Any])
        }
    }

    let node: KubernetesResource
    let context: String
    private(set) var targets: [Target] = []
    private(set) var skipped: [String] = []
    private(set) var blockers: [String] = []
    private(set) var terminating: Set<String> = []
    var evictions: [String] { targets.map(\.label) }
    var canDrain: Bool { blockers.isEmpty }

    mutating func block(_ target: Target, error: KubernetesError) {
        targets.removeAll { $0 == target }
        blockers.append("\(target.label) · \(error.rawValue)")
        blockers.sort()
    }

    init(node: KubernetesResource, pods: Data, context: String = "") throws {
        guard node.canManageNode else { throw KubernetesError.invalidTarget }
        self.node = node
        self.context = context
        typealias Object = [String: Any]
        for item in try KubernetesResource.items(pods) {
            guard let spec = item["spec"] as? Object else { throw KubernetesError.invalidResponse }
            guard spec["nodeName"] as? String == node.name else { continue }
            guard let metadata = item["metadata"] as? Object,
                  let name = metadata["name"] as? String, KubernetesClient.validName(name),
                  let namespace = metadata["namespace"] as? String, KubernetesClient.validName(namespace) else {
                throw KubernetesError.invalidResponse
            }
            let label = "\(namespace)/\(name)"
            let annotations = metadata["annotations"] as? Object
            let controllers = (metadata["ownerReferences"] as? [Object] ?? []).filter { $0["controller"] as? Bool == true }
            let owner = controllers.first
            let kind = owner?["kind"] as? String ?? ""
            let phase = (item["status"] as? Object)?["phase"] as? String
            let volumes = spec["volumes"] as? [Object] ?? []
            if annotations?["kubernetes.io/config.mirror"] != nil {
                skipped.append("\(label) · Mirror pod")
            } else if kind == "DaemonSet" {
                skipped.append("\(label) · DaemonSet")
            } else if phase == "Succeeded" || phase == "Failed" {
                skipped.append("\(label) · Completed")
            } else if metadata["deletionTimestamp"] != nil {
                guard let uid = metadata["uid"] as? String, !uid.isEmpty else { throw KubernetesError.invalidResponse }
                skipped.append("\(label) · Terminating")
                terminating.insert(uid)
            } else if controllers.count != 1 || (owner?["uid"] as? String)?.isEmpty != false ||
                        !["ReplicaSet", "StatefulSet", "Job", "ReplicationController"].contains(kind) {
                blockers.append("\(label) · Unmanaged or unknown controller")
            } else if volumes.contains(where: { $0["emptyDir"] != nil || $0["hostPath"] != nil }) {
                blockers.append("\(label) · Local storage (emptyDir or hostPath)")
            } else {
                guard let uid = metadata["uid"] as? String, !uid.isEmpty,
                      let version = metadata["resourceVersion"] as? String, !version.isEmpty else {
                    throw KubernetesError.invalidResponse
                }
                targets.append(Target(namespace: namespace, name: name, uid: uid, version: version))
            }
        }
        targets.sort { $0.label < $1.label }
        skipped.sort()
        blockers.sort()
    }
}

enum KubernetesColumn: String, Sendable {
    case detail = "Details", address = "Address", ports = "Ports"
    case name = "Name", namespace = "Namespace", cpu = "CPU", memory = "Memory"
    case disk = "Disk", taints = "Taints", roles = "Roles"
    case containers = "Containers", restarts = "Restarts", controller = "Controlled by"
    case node = "Node", qos = "QoS", status = "Status", age = "Age"
    case desired = "Desired", ready = "Ready", updated = "Updated", available = "Available"
    case succeeded = "Succeeded", failed = "Failed", active = "Active", schedule = "Schedule", lastRun = "Last run"

    func sorted(_ rows: [KubernetesResource], ascending: Bool) -> [KubernetesResource] {
        func ordered<T: Comparable>(_ lhs: T?, _ rhs: T?) -> Bool {
            guard let lhs else { return false }
            guard let rhs else { return true }
            return ascending ? lhs < rhs : lhs > rhs
        }

        if self == .cpu || self == .memory {
            let values = rows.map { row -> Double? in
                if row.kind == .nodes { return row.nodeUsage[self] }
                return KubernetesResource.quantity(self == .cpu ? row.cpu : row.memory)
            }
            return rows.indices.sorted { ordered(values[$0], values[$1]) }.map { rows[$0] }
        }
        return rows.sorted { a, b in
            switch self {
            case .disk: return ordered(a.nodeUsage[.disk], b.nodeUsage[.disk])
            case .taints: return ordered(a.taints.count, b.taints.count)
            case .roles: return compare(a.roles.joined(), b.roles.joined(), ascending)
            case .cpu, .memory: return false
            case .age: return ordered(a.ageSeconds, b.ageSeconds)
            case .desired, .ready, .updated, .available, .succeeded, .failed, .active:
                return ordered(a.controllerCounts[self], b.controllerCounts[self])
            case .lastRun: return ordered(a.lastRun, b.lastRun)
            case .schedule: return compare(a.controllerValue(self), b.controllerValue(self), ascending)
            case .containers: return ordered(a.containers.count, b.containers.count)
            case .restarts: return ordered(Int(a.restarts), Int(b.restarts))
            case .detail: return compare(a.detail, b.detail, ascending)
            case .address: return compare(a.serviceAddress, b.serviceAddress, ascending)
            case .ports: return compare(a.servicePorts, b.servicePorts, ascending)
            case .name: return compare(a.name, b.name, ascending)
            case .namespace: return compare(a.namespace, b.namespace, ascending)
            case .controller: return compare(a.controller, b.controller, ascending)
            case .node: return compare(a.node, b.node, ascending)
            case .qos: return compare(a.qos, b.qos, ascending)
            case .status: return compare(a.status, b.status, ascending)
            }
        }
    }

    private func compare(_ lhs: String, _ rhs: String, _ ascending: Bool) -> Bool {
        guard !lhs.isEmpty else { return false }
        guard !rhs.isEmpty else { return true }
        return lhs.localizedStandardCompare(rhs) == (ascending ? .orderedAscending : .orderedDescending)
    }
}
