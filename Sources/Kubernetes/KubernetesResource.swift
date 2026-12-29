import Foundation

enum KubernetesKind: String, CaseIterable, Identifiable, Sendable {
    case pods, deployments
    case statefulSets = "statefulsets"
    case daemonSets = "daemonsets"
    case jobs
    case cronJobs = "cronjobs"
    case services, ingresses
    case configMaps = "configmaps"
    case persistentVolumeClaims = "persistentvolumeclaims"
    case nodes, events

    var id: String { rawValue }
    var namespaced: Bool { self != .nodes }

    var title: String {
        switch self {
        case .statefulSets: "StatefulSets"
        case .daemonSets: "DaemonSets"
        case .cronJobs: "CronJobs"
        case .configMaps: "ConfigMaps"
        case .persistentVolumeClaims: "PersistentVolumeClaims"
        default: rawValue.capitalized
        }
    }

    var api: String {
        switch self {
        case .deployments, .statefulSets, .daemonSets: "/apis/apps/v1"
        case .jobs, .cronJobs: "/apis/batch/v1"
        case .ingresses: "/apis/networking.k8s.io/v1"
        default: "/api/v1"
        }
    }
}

struct KubernetesResource: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let namespace: String
    let kind: KubernetesKind
    let status: String
    let detail: String
    let age: String
    let containers: [String]
    let ports: [Int]

    private typealias Object = [String: Any]

    static func items(_ data: Data) throws -> [[String: Any]] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? Object,
              let items = list["items"] as? [Object] else { throw KubernetesError.invalidResponse }
        return items
    }

    static func parseList(_ data: Data, kind: KubernetesKind) throws -> [KubernetesResource] {
        let now = Date()
        let rows = try items(data).map { try KubernetesResource($0, kind: kind, now: now) }
        return rows.sorted { ($0.namespace, $0.name) < ($1.namespace, $1.name) }
    }

    private init(_ item: Object, kind: KubernetesKind, now: Date) throws {
        guard let metadata = item["metadata"] as? Object, let name = metadata["name"] as? String else {
            throw KubernetesError.invalidResponse
        }
        let namespace = metadata["namespace"] as? String ?? ""
        self.name = name
        self.namespace = namespace
        self.kind = kind
        id = metadata["uid"] as? String ?? "\(kind.rawValue)/\(namespace)/\(name)"
        let creation = metadata["creationTimestamp"] as? String
        let lastEvent = item["lastTimestamp"] as? String ?? item["eventTime"] as? String
        age = Self.age(of: kind == .events ? lastEvent ?? creation : creation, now: now)

        let spec = item["spec"] as? Object ?? [:]
        let state = item["status"] as? Object ?? [:]
        let phase = state["phase"] as? String ?? "Unknown"
        let conditions = state["conditions"] as? [Object] ?? []
        let parts = spec["containers"] as? [Object] ?? []
        containers = parts.compactMap { $0["name"] as? String }
        let endpoints = kind == .services ? spec["ports"] as? [Object] ?? []
            : parts.flatMap { $0["ports"] as? [Object] ?? [] }
        let tcp = endpoints.filter { ($0["protocol"] as? String ?? "TCP") == "TCP" }
        ports = Set(tcp.compactMap { $0[kind == .services ? "port" : "containerPort"] as? Int }).sorted()

        switch kind {
        case .pods:
            let statuses = state["containerStatuses"] as? [Object] ?? []
            let ready = statuses.filter { $0["ready"] as? Bool == true }.count
            let restarts = statuses.reduce(0) { $0 + ($1["restartCount"] as? Int ?? 0) }
            let waiting = statuses.compactMap { status -> String? in
                let state = status["state"] as? Object
                return (state?["waiting"] as? Object)?["reason"] as? String
            }.first
            status = metadata["deletionTimestamp"] != nil ? "Terminating" : waiting ?? phase
            detail = "\(ready)/\(parts.count) ready · \(restarts) restarts"
        case .deployments, .statefulSets, .daemonSets:
            let daemon = kind == .daemonSets
            let desired = daemon ? state["desiredNumberScheduled"] as? Int ?? 0 : spec["replicas"] as? Int ?? 1
            let ready = state[daemon ? "numberReady" : "readyReplicas"] as? Int ?? 0
            status = "\(ready)/\(desired) ready"
            let template = spec["template"] as? Object
            let pod = template?["spec"] as? Object
            detail = (pod?["containers"] as? [Object] ?? []).compactMap { $0["image"] as? String }.joined(separator: ", ")
        case .jobs:
            let succeeded = state["succeeded"] as? Int ?? 0
            let desired = spec["completions"] as? Int ?? 1
            let condition = conditions.first { $0["status"] as? String == "True" }
            status = condition?["type"] as? String ?? "Active"
            detail = "\(succeeded)/\(desired) completed"
        case .cronJobs:
            status = spec["suspend"] as? Bool == true ? "Suspended" : "Scheduled"
            detail = spec["schedule"] as? String ?? ""
        case .services:
            status = spec["type"] as? String ?? "ClusterIP"
            let address = spec["clusterIP"] as? String ?? spec["externalName"] as? String ?? ""
            let portsText = endpoints.compactMap { port -> String? in
                guard let number = port["port"] as? Int else { return nil }
                return "\(number)/\(port["protocol"] as? String ?? "TCP")"
            }
            detail = ([address] + portsText).filter { !$0.isEmpty }.joined(separator: " · ")
        case .ingresses:
            status = spec["ingressClassName"] as? String ?? "Ingress"
            detail = (spec["rules"] as? [Object] ?? []).compactMap { $0["host"] as? String }.joined(separator: ", ")
        case .configMaps:
            let count = (item["data"] as? Object ?? [:]).count + (item["binaryData"] as? Object ?? [:]).count
            status = "\(count) keys"
            detail = item["immutable"] as? Bool == true ? "Immutable" : ""
        case .persistentVolumeClaims:
            status = phase
            let capacity = state["capacity"] as? Object
            detail = [capacity?["storage"], spec["storageClassName"]].compactMap { $0 as? String }.joined(separator: " · ")
        case .nodes:
            let ready = conditions.first { $0["type"] as? String == "Ready" }
            status = ready?["status"] as? String == "True" ? "Ready" : "NotReady"
            detail = (state["nodeInfo"] as? Object)?["kubeletVersion"] as? String ?? ""
        case .events:
            status = item["type"] as? String ?? "Event"
            let object = item["involvedObject"] as? Object
            detail = [object?["name"], item["reason"], item["message"]].compactMap { $0 as? String }.joined(separator: " · ")
        }
    }

    private static func age(of timestamp: String?, now: Date) -> String {
        guard let timestamp, let date = (try? Date(timestamp, strategy: .iso8601))
            ?? (try? Date(timestamp, strategy: .iso8601.time(includingFractionalSeconds: true))) else { return "—" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case 0..<60: return "\(seconds)s"
        case 60..<3600: return "\(seconds / 60)m"
        case 3600..<86400: return "\(seconds / 3600)h"
        default: return "\(seconds / 86400)d"
        }
    }
}
