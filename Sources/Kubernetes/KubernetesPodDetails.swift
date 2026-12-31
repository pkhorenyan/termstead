import Foundation

struct KubernetesPodDetails: Hashable, Sendable {
    struct Section: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let rows: [Row]
    }

    struct Row: Hashable, Sendable {
        let label: String
        let value: String
    }

    struct Failure: Identifiable, Hashable, Sendable {
        let id: String
        let reason: String
        let exitCode: String
        let finishedAt: String?
        let previous: Bool
    }

    let failures: [Failure]
    let sections: [Section]

    init(pod: KubernetesResource, data: Data, events: Data? = nil, metrics: Data? = nil) throws {
        guard let item = try? JSONSerialization.jsonObject(with: data) as? Object else {
            throw KubernetesError.invalidResponse
        }
        let metadata = item.object("metadata")
        guard metadata.string("name") == pod.name, metadata.string("namespace") == pod.namespace,
              let uid = metadata.string("uid") else { throw KubernetesError.invalidResponse }
        guard uid == pod.id else { throw KubernetesError.replacedPod }

        let spec = item.object("spec"), status = item.object("status")
        failures = ["initContainerStatuses", "containerStatuses", "ephemeralContainerStatuses"]
            .flatMap { status.objects($0) }
            .compactMap { container in
                let current = container.object("state").object("terminated")
                let previous = current.isEmpty
                let termination = previous ? container.object("lastState").object("terminated") : current
                guard let name = container.string("name"), let code = termination.string("exitCode"),
                      code != "0" else { return nil }
                return Failure(id: name, reason: termination.string("reason") ?? "Error",
                               exitCode: code, finishedAt: termination.string("finishedAt"), previous: previous)
            }
        var groups: [Section] = []
        func section(_ id: String, _ title: String, _ rows: Rows) {
            if !rows.values.isEmpty { groups.append(Section(id: id, title: title, rows: rows.values)) }
        }
        section("metadata", "Metadata", Self.metadataRows(metadata))
        section("status", "Status", Self.statusRows(metadata, spec, status))
        section("metrics", "Resource usage", Self.metricRows(metrics, pod: pod))
        section("scheduling", "Scheduling", Self.schedulingRows(spec))

        var conditions = Rows()
        for entry in status.objects("conditions") {
            conditions.add(entry.string("type") ?? "Condition", entry.string("status"), entry.string("reason"),
                           entry.string("message"), entry.string("lastTransitionTime"))
        }
        section("conditions", "Conditions", conditions)

        for (id, title, key) in [("init", "Init container", "initContainer"),
                                 ("container", "Container", "container"),
                                 ("ephemeral", "Ephemeral container", "ephemeralContainer")] {
            let statuses = status.objects(key + "Statuses")
            for container in spec.objects(key + "s") {
                guard let name = container.string("name") else { continue }
                let state = statuses.first { $0.string("name") == name } ?? [:]
                section("\(id)/\(name)", "\(title) · \(name)", Self.containerRows(container, state))
            }
        }
        section("volumes", "Volumes", Self.volumeRows(spec))
        section("events", "Events", Self.eventRows(events, uid: uid))
        sections = groups
    }

    private struct Rows {
        var values: [Row] = []

        mutating func add(_ label: String, _ fields: String?...) {
            let text = fields.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !text.isEmpty { values.append(Row(label: label, value: text)) }
        }

        mutating func resources(_ spec: Object, _ status: Object) {
            let desired = spec.object("resources"), applied = status.object("resources")
            for (key, label) in [("requests", "Requests"), ("limits", "Limits")] {
                let configured = desired.object(key).pairs
                let current = applied.object(key).pairs
                add(label, configured)
                if configured != current { add("Applied " + key, current) }
            }
            add("Allocated", status.object("allocatedResources").pairs)
        }
    }

    private static func metadataRows(_ metadata: Object) -> Rows {
        var rows = Rows()
        rows.add("Name", metadata.string("name"))
        rows.add("Namespace", metadata.string("namespace"))
        rows.add("Created", metadata.string("creationTimestamp"))
        rows.add("Deleting since", metadata.string("deletionTimestamp"))
        rows.add("UID", metadata.string("uid"))
        for owner in metadata.objects("ownerReferences") {
            rows.add("Owner", owner.string("kind"), owner.string("name"))
        }
        rows.add("Labels", metadata.object("labels").pairs)
        // Annotation values can contain a complete last-applied manifest, including inline credentials.
        rows.add("Annotations", metadata.object("annotations").keys.sorted().joined(separator: ", "))
        return rows
    }

    private static func statusRows(_ metadata: Object, _ spec: Object, _ status: Object) -> Rows {
        var rows = Rows()
        rows.add("Phase", metadata.string("deletionTimestamp") == nil ? status.string("phase") : "Terminating",
                 status.string("reason"), status.string("message"))
        rows.add("Started", status.string("startTime"))
        rows.add("Node", spec.string("nodeName"))
        for (key, label) in [("hostIP", "Host IPs"), ("podIP", "Pod IPs")] {
            let ips = status.objects(key + "s").compactMap { $0.string("ip") }
            rows.add(label, ips.isEmpty ? status.string(key) : ips.joined(separator: ", "))
        }
        rows.add("Service account", spec.string("serviceAccountName"))
        rows.add("QoS class", status.string("qosClass"))
        rows.add("Runtime class", spec.string("runtimeClassName"))
        rows.add("Restart policy", spec.string("restartPolicy"))
        rows.add("Termination grace", (spec["terminationGracePeriodSeconds"] as? Int).map { "\($0)s" })
        rows.add("Image pull secrets", spec.objects("imagePullSecrets").compactMap { $0.string("name") }.joined(separator: ", "))
        rows.resources(spec, status)
        rows.add("Overhead", spec.object("overhead").pairs)
        return rows
    }

    private static func schedulingRows(_ spec: Object) -> Rows {
        var rows = Rows()
        rows.add("Scheduler", spec.string("schedulerName"))
        rows.add("Priority", spec.string("priorityClassName"), spec.string("priority"))
        rows.add("Preemption", spec.string("preemptionPolicy"))
        rows.add("Node selector", spec.object("nodeSelector").pairs)
        for gate in spec.objects("schedulingGates") { rows.add("Gate", gate.string("name")) }
        for rule in spec.objects("tolerations") {
            rows.add("Toleration", rule.string("key"), rule.string("operator"), rule.string("value"),
                     rule.string("effect"), rule.string("tolerationSeconds").map { $0 + "s" })
        }
        for rule in spec.objects("topologySpreadConstraints") {
            rows.add("Topology spread", rule.string("topologyKey"), rule.string("whenUnsatisfiable"),
                     rule.string("maxSkew").map { "max skew " + $0 }, rule.object("labelSelector").summary)
        }
        for (key, label) in [("nodeAffinity", "Node affinity"), ("podAffinity", "Pod affinity"),
                             ("podAntiAffinity", "Pod anti-affinity")] {
            rows.add(label, spec.object("affinity").object(key).summary)
        }
        return rows
    }

    private static func containerRows(_ spec: Object, _ status: Object) -> Rows {
        var rows = Rows()
        rows.add("State", stateText(status.object("state")) ?? "Unknown")
        rows.add("Last state", stateText(status.object("lastState")))
        rows.add("Ready", (status["ready"] as? Bool).map { $0 ? "Yes" : "No" })
        rows.add("Restarts", status.string("restartCount"))
        rows.add("Target container", spec.string("targetContainerName"))
        rows.add("Image", spec.string("image") ?? status.string("image"))
        rows.add("Image ID", status.string("imageID"))
        rows.add("Container ID", status.string("containerID"))
        rows.add("Pull policy", spec.string("imagePullPolicy"))
        rows.add("Restart policy", spec.string("restartPolicy"))
        rows.resources(spec, status)
        for port in spec.objects("ports") {
            guard let number = port.string("containerPort") else { continue }
            rows.add("Port", port.string("name"), number + "/" + (port.string("protocol") ?? "TCP"),
                     port.string("hostPort").map { "host port " + $0 })
        }
        for mount in spec.objects("volumeMounts") {
            rows.add("Mount", mount.string("mountPath"), mount.string("name"), mount.string("subPath"),
                     mount["readOnly"] as? Bool == true ? "read-only" : "read-write")
        }
        // Never expand Secret objects or display literal environment values.
        rows.add("Environment", spec.objects("env").compactMap { $0.string("name") }.joined(separator: ", "))
        for source in spec.objects("envFrom") + spec.objects("env").map({ $0.object("valueFrom") }) {
            for (key, label) in [("secretRef", "Secret"), ("secretKeyRef", "Secret"),
                                 ("configMapRef", "ConfigMap"), ("configMapKeyRef", "ConfigMap")] {
                rows.add(label, source.object(key).string("name"), source.object(key).string("key"))
            }
        }
        for key in ["liveness", "readiness", "startup"] {
            let probe = spec.object(key + "Probe")
            guard let kind = ["httpGet", "tcpSocket", "grpc", "exec"].first(where: { probe[$0] != nil }) else { continue }
            rows.add(key.capitalized, kind, probe.object(kind).string("port"), probe.object(kind).string("path"),
                     probe.string("periodSeconds").map { "every " + $0 + "s" })
        }
        return rows
    }

    private static func stateText(_ state: Object) -> String? {
        guard let key = ["running", "waiting", "terminated"].first(where: { state[$0] != nil }) else { return nil }
        let details = state.object(key)
        return [key.capitalized, details.string("reason"), details.string("exitCode").map { "exit " + $0 },
                details.string("startedAt").map { "started " + $0 }, details.string("finishedAt").map { "finished " + $0 },
                details.string("message")].compactMap { $0 }.joined(separator: " · ")
    }

    private static func volumeRows(_ spec: Object) -> Rows {
        var rows = Rows()
        for volume in spec.objects("volumes") {
            guard let name = volume.string("name"), let type = volume.keys.first(where: { $0 != "name" }) else { continue }
            let source = volume.object(type)
            let projections = source.objects("sources").compactMap { entry -> String? in
                guard let key = entry.keys.first else { return nil }
                return entry.object(key).string("name").map { "\(key)/\($0)" } ?? key
            }
            rows.add(name, type, source.string("claimName"), source.string("secretName"), source.string("name"),
                     source.string("path"), source.string("medium"), source.string("sizeLimit"), source.string("driver"),
                     projections.joined(separator: ", "))
        }
        return rows
    }

    private static func eventRows(_ data: Data?, uid: String) -> Rows {
        var rows = Rows()
        guard let data, let events = try? KubernetesResource.items(data) else {
            rows.add("Events", "Unavailable")
            return rows
        }
        func timestamp(_ event: Object) -> String {
            event.object("series").string("lastObservedTime") ?? event.string("lastTimestamp")
                ?? event.string("eventTime") ?? event.object("metadata").string("creationTimestamp") ?? ""
        }
        let matching = events.filter { $0.object("involvedObject").string("uid") == uid }
        for event in matching.sorted(by: { timestamp($0) > timestamp($1) }) {
            let count = event.object("series").string("count") ?? event.string("count")
            rows.add(event.string("reason") ?? "Event", event.string("type"), timestamp(event),
                     count.map { "×" + $0 }, event.string("message"))
        }
        if matching.isEmpty { rows.add("Events", "No events") }
        return rows
    }

    private static func metricRows(_ data: Data?, pod: KubernetesResource) -> Rows {
        var rows = Rows()
        guard let data, let metrics = try? JSONSerialization.jsonObject(with: data) as? Object else { return rows }
        let metadata = metrics.object("metadata")
        guard metadata.string("namespace") == pod.namespace, metadata.string("name") == pod.name,
              metadata.string("uid").map({ $0 == pod.id }) ?? true else { return rows }
        for container in metrics.objects("containers") {
            guard let name = container.string("name") else { continue }
            let usage = container.object("usage")
            rows.add(name, usage.string("cpu").map { "CPU " + $0 }, usage.string("memory").map { "Memory " + $0 })
        }
        if !rows.values.isEmpty { rows.add("Sample", metrics.string("timestamp"), metrics.string("window")) }
        return rows
    }
}

private typealias Object = [String: Any]

private extension Dictionary where Key == String, Value == Any {
    func object(_ key: String) -> Object { self[key] as? Object ?? [:] }
    func objects(_ key: String) -> [Object] { self[key] as? [Object] ?? [] }
    func string(_ key: String) -> String? { self[key] as? String ?? (self[key] as? NSNumber)?.stringValue }

    var pairs: String {
        keys.sorted().compactMap { key in string(key).map { key + "=" + $0 } }.joined(separator: ", ")
    }

    var summary: String? {
        guard !isEmpty, let data = try? JSONSerialization.data(withJSONObject: self, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

struct KubernetesNodeDiagnostics: Sendable {
    struct Allocation: Sendable {
        let requests: Double
        let limits: Double?
    }

    let allocations: [String: Allocation]?
    let events: [KubernetesPodDetails.Row]?

    init(node: KubernetesResource, pods: Data?, events: Data?) {
        let assigned = pods.flatMap { try? KubernetesResource.items($0) }?.filter { pod in
            pod.object("spec").string("nodeName") == node.name &&
                !["Succeeded", "Failed"].contains(pod.object("status").string("phase") ?? "")
        }
        allocations = assigned.map { pods in
            var result: [String: Allocation] = [:]
            for key in ["cpu", "memory"] {
                let requests = Self.total(pods, key: key, field: "requests")
                let limits = Self.total(pods, key: key, field: "limits")
                if let requests { result[key] = Allocation(requests: requests, limits: limits) }
            }
            return result
        }
        self.events = events.flatMap { try? KubernetesResource.items($0) }.map { items in
            items.filter { $0.object("involvedObject").string("uid") == node.id }
                .sorted { Self.timestamp($0) > Self.timestamp($1) }
                .prefix(10).map { event in
                    .init(label: event.string("reason") ?? "Event",
                          value: [Self.timestamp(event), event.string("message")].compactMap { $0 }.joined(separator: " · "))
                }
        }
    }

    private static func timestamp(_ event: Object) -> String {
        event.object("series").string("lastObservedTime") ?? event.string("lastTimestamp")
            ?? event.string("eventTime") ?? event.object("metadata").string("creationTimestamp") ?? ""
    }

    private static func total(_ pods: [Object], key: String, field: String) -> Double? {
        var sum = 0.0
        for pod in pods {
            let spec = pod.object("spec")
            let fallback = field == "requests" ? 0.0 : nil
            func amount(_ container: Object) -> Double? {
                guard let value = container.object("resources").object(field).string(key) else { return fallback }
                return KubernetesResource.quantity(value)
            }
            let containers = spec.objects("containers")
            var running = 0.0
            var peak = 0.0
            for initContainer in spec.objects("initContainers") {
                guard let value = amount(initContainer) else { return nil }
                peak = max(peak, running + value)
                if initContainer.string("restartPolicy") == "Always" { running += value }
            }
            for container in containers {
                guard let value = amount(container) else { return nil }
                running += value
            }
            let override = spec.object("resources").object(field).string(key)
            let overhead = spec.object("overhead").string(key) ?? "0"
            guard let extra = KubernetesResource.quantity(overhead) else { return nil }
            if let override {
                guard let value = KubernetesResource.quantity(override) else { return nil }
                sum += value + extra
            } else {
                sum += max(peak, running) + extra
            }
        }
        return sum
    }
}
