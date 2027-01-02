import Foundation

struct KubernetesDashboard: Sendable {
    struct Health: Sendable {
        let total: Int
        let ready: Int
        let succeeded: Int
        let unhealthyByNamespace: [String: Int]
        var unhealthy: Int { total - ready - succeeded }
    }

    struct Usage: Sendable {
        let used: Double?
        let allocatable: Double?

        var percent: Double? {
            guard let used, let allocatable, allocatable > 0 else { return nil }
            let value = used / allocatable * 100
            return value.isFinite ? value : nil
        }
    }

    static let workloadKinds: [KubernetesKind] = [.deployments, .replicaSets, .statefulSets, .daemonSets, .jobs, .cronJobs]

    let nodes: Health?
    let pods: Health?
    var unhealthyByNamespace: [String: Int] { pods?.unhealthyByNamespace ?? [:] }
    let cpu: Usage
    let memory: Usage
    let workloads: [KubernetesKind: Int]
    let warnings: [KubernetesResource]?
    let connectionError: KubernetesError?
    let metricsError: KubernetesError?

    var metricsNote: String? {
        guard cpu.used == nil || memory.used == nil else { return nil }
        switch metricsError {
        case .notFound: return "Metrics API unavailable. Check whether Metrics Server is installed."
        case .forbidden: return "Access denied to node metrics. Check permissions for nodes.metrics.k8s.io."
        case .some(let error): return "Node metrics unavailable. " + error.localizedDescription
        case nil: return "Node metrics are incomplete. Usage is shown when all nodes report data."
        }
    }

    var hasData: Bool {
        nodes != nil || pods != nil || warnings != nil || !workloads.isEmpty || cpu.used != nil || memory.used != nil
    }

    private typealias Object = [String: Any]

    init(nodes: Data?, metrics: Data?, pods: Data?, events: Data?, workloads: [KubernetesKind: Int],
         connectionError: KubernetesError? = nil, metricsError: KubernetesError? = nil) {
        self.connectionError = connectionError
        self.metricsError = metricsError
        self.workloads = workloads
        warnings = events.flatMap { try? KubernetesResource.warnings($0) }
        self.pods = pods.flatMap { try? KubernetesResource.items($0) }.map { Self.health($0, pods: true) }
        let inventory = nodes.flatMap { try? KubernetesResource.items($0) }
        self.nodes = inventory.map { Self.health($0, pods: false) }

        let capacity = inventory?.map { ($0["status"] as? Object)?["allocatable"] as? Object ?? [:] }
        let samples = Self.samples(metrics, nodes: inventory)
        cpu = Usage(used: Self.total(samples, "cpu"), allocatable: Self.total(capacity, "cpu"))
        memory = Usage(used: Self.total(samples, "memory"), allocatable: Self.total(capacity, "memory"))
    }

    private static func health(_ items: [Object], pods: Bool) -> Health {
        var ready = 0, succeeded = 0
        var unhealthyByNamespace: [String: Int] = [:]
        for item in items {
            switch KubernetesResource.health(item, isPod: pods) {
            case .succeeded: succeeded += 1
            case .ready: ready += 1
            case .unhealthy:
                if pods, let namespace = (item["metadata"] as? Object)?["namespace"] as? String {
                    unhealthyByNamespace[namespace, default: 0] += 1
                }
            }
        }
        return Health(total: items.count, ready: ready, succeeded: succeeded, unhealthyByNamespace: unhealthyByNamespace)
    }

    // Do not divide a partial metrics sample by the entire cluster's allocatable resources.
    private static func samples(_ data: Data?, nodes: [Object]?) -> [Object]? {
        guard let data, let items = try? KubernetesResource.items(data) else { return nil }
        var byName: [String: Object] = [:]
        for item in items {
            guard let name = (item["metadata"] as? Object)?["name"] as? String,
                  byName[name] == nil, let usage = item["usage"] as? Object else { return nil }
            byName[name] = usage
        }
        guard let nodes else { return Array(byName.values) }
        var samples: [Object] = []
        for node in nodes {
            guard let name = (node["metadata"] as? Object)?["name"] as? String,
                  let usage = byName.removeValue(forKey: name) else { return nil }
            samples.append(usage)
        }
        return samples
    }

    private static func total(_ values: [Object]?, _ resource: String) -> Double? {
        guard let values, !values.isEmpty else { return nil }
        var total = 0.0
        for value in values {
            guard let raw = value[resource] as? String, let amount = KubernetesResource.quantity(raw) else { return nil }
            total += amount
        }
        return total.isFinite ? total : nil
    }
}
