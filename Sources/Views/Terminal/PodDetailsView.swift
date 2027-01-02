import SwiftUI

struct PodDetailsView: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    let pod: KubernetesResource
    let revision: Int
    let openFailureLogs: (KubernetesPodDetails.Failure) -> Void
    @State private var details: KubernetesPodDetails?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let error {
                    Text(error).foregroundStyle(theme.ansiRed.color)
                } else if let details {
                    ForEach(details.failures) { failure in
                        VStack(alignment: .leading, spacing: 8) {
                            Label("\(failure.id) · \(failure.reason) · Exit \(failure.exitCode)",
                                  systemImage: "exclamationmark.triangle")
                                .font(SBFont.ui(14, .semibold))
                                .foregroundStyle(theme.ansiYellow.color)
                            if let finished = failure.finishedAt {
                                Text(finished).font(SBFont.ui(13)).foregroundStyle(theme.textSecondary.color)
                            }
                            if !failure.previous || !pod.previousContainers.contains(failure.id) {
                                Button { openFailureLogs(failure) } label: {
                                    Label(failure.previous ? "Previous logs" : "Logs", systemImage: "doc.text")
                                }
                                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 27, horizontalPadding: 8))
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.selected.color, in: RoundedRectangle(cornerRadius: 8))
                    }
                    ForEach(details.sections) { section in
                        DetailHeading(title: section.title)
                        ResourceDetailRows(rows: section.rows, age: section.id == "metadata" ? pod.age : nil)
                        if section.id == "metadata" {
                            ResourceMetadata(labels: details.labels, annotations: details.annotationKeys)
                        }
                    }
                } else {
                    ProgressView("Loading pod details…")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
        .task(id: revision) {
            do {
                let result = try await client.podDetails(pod: pod, context: context)
                guard !Task.isCancelled else { return }
                details = result
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}


struct ResourceDetailsView: View {
    @Environment(\.theme) private var theme
    let resource: KubernetesResource
    let model: KubernetesBrowser
    let openLogs: (KubernetesResource, String?) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                DetailHeading(title: "Properties")
                ResourceDetailRows(rows: metadata, age: resource.age)
                ResourceMetadata(labels: resource.labels, annotations: resource.annotationKeys)
                if let node = resource.nodeDetails {
                    NodeProperties(resource: resource, node: node)
                    NodeDiagnosticsView(resource: resource, model: model)
                }

                if resource.kind != .nodes && !resource.details.isEmpty {
                    DetailHeading(title: resource.kind.title)
                    ResourceDetailRows(rows: resource.details)
                }
                if resource.kind == .secrets, let client = model.client, let context = model.context {
                    SecretValuesView(client: client, context: context.name, resource: resource)
                        .id(SecretIdentity(context: context.name, uid: resource.id, version: resource.resourceVersion))
                }
                if resource.kind == .ingresses || resource.kind == .services {
                    NetworkDetails(resource: resource, model: model, openLogs: openLogs)
                }
                ForEach(resource.schedulingRules.keys.sorted(), id: \.self) { key in
                    MetadataGroup(title: key, values: resource.schedulingRules[key] ?? [])
                }
                if resource.kind == .deployments {
                    DeploymentRevisions(resource: resource, model: model)
                }
                if resource.kind == .daemonSets || resource.kind == .statefulSets {
                    ControllerPods(resource: resource, model: model)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
    }

    private var metadata: [KubernetesPodDetails.Row] {
        var rows: [KubernetesPodDetails.Row] = [.init(label: "Name", value: resource.name)]
        if !resource.namespace.isEmpty { rows.append(.init(label: "Namespace", value: resource.namespace)) }
        if let created = resource.created { rows.append(.init(label: "Created", value: created)) }
        if resource.kind != .nodes && !resource.kind.isController {
            rows.append(.init(label: "UID", value: resource.id))
        }
        return rows
    }
}

// Reset the displayed values and decoded state together on rotation.
private struct SecretIdentity: Hashable {
    let context: String
    let uid: String
    let version: String?
}

private struct SecretValuesView: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    let resource: KubernetesResource
    @State private var values: [String: String]?
    @State private var error: String?

    var body: some View {
        DetailHeading(title: "Data")
            .task {
                do {
                    let result = try await client.secretValues(resource, context: context)
                    guard !Task.isCancelled else { return }
                    values = result
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        if let error {
            Text(error).foregroundStyle(theme.ansiRed.color)
        } else if let values {
            if values.isEmpty { Text("No keys").foregroundStyle(theme.textSecondary.color) }
            ForEach(values.keys.sorted(), id: \.self) { key in
                SecretValueRow(name: key, encoded: values[key] ?? "")
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

private struct SecretValueRow: View {
    @Environment(\.theme) private var theme
    let name: String
    let encoded: String
    @State private var decoded = false

    private var displayValue: String {
        guard decoded else { return encoded }
        guard let bytes = Data(base64Encoded: encoded) else { return "Invalid Base64" }
        return String(data: bytes, encoding: .utf8) ?? "Binary data · \(bytes.count) bytes"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(SBFont.ui(13, .semibold))
                Spacer()
                Text(decoded ? "Decoded" : "Base64").foregroundStyle(theme.textSecondary.color)
                Button(decoded ? "Show Base64" : "Decode") { decoded.toggle() }
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 27, horizontalPadding: 8))
            }
            Text(verbatim: encoded.isEmpty ? "Empty value" : displayValue)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

private struct NodeDiagnosticsView: View {
    @Environment(\.theme) private var theme
    let resource: KubernetesResource
    let model: KubernetesBrowser
    @State private var diagnostics: KubernetesNodeDiagnostics?

    var body: some View {
        Text("Pod resources").font(SBFont.ui(15, .semibold))
            .task(id: model.revision) {
                guard let client = model.client, let context = model.context else { return }
                let data = await client.nodeDiagnosticsData(resource, context: context.name)
                guard !Task.isCancelled else { return }
                diagnostics = KubernetesNodeDiagnostics(node: resource, pods: data.pods, events: data.events)
            }
        Divider1(theme.border)
        if let diagnostics {
            if let allocations = diagnostics.allocations {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Resource").gridColumnAlignment(.leading)
                        Text("Usage").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Requests").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("Limits").frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .font(SBFont.ui(12, .semibold))
                    .foregroundStyle(theme.textSecondary.color)
                    Divider1(theme.border)
                    ForEach(["cpu", "memory"], id: \.self) { key in
                        GridRow {
                            Text(key == "cpu" ? "CPU" : "Memory").font(SBFont.ui(13, .medium))
                            Text(key == "cpu" ? resource.cpu : resource.memory)
                            Text(format(allocations[key]?.requests, key: key))
                            Text(format(allocations[key]?.limits, key: key))
                        }
                        .monospacedDigit()
                    }
                }.font(SBFont.ui(13))
                if allocations.values.contains(where: { $0.limits == nil }) {
                    Text("—  No aggregate limit")
                        .font(SBFont.ui(12)).foregroundStyle(theme.textSecondary.color)
                }
            } else {
                Text("Pod allocations unavailable")
            }
            DetailHeading(title: "Recent events")
            if let events = diagnostics.events {
                if events.isEmpty { Text("No events") }
                ResourceDetailRows(rows: events)
            } else {
                Text("Events unavailable")
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func format(_ value: Double?, key: String) -> String {
        guard let value else { return "—" }
        let number = key == "cpu" ? value * 1000 : value / 1048576
        return number.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) + (key == "cpu" ? "m" : "Mi")
    }
}

private struct NodeProperties: View {
    @Environment(\.theme) private var theme
    let resource: KubernetesResource
    let node: KubernetesResource.NodeDetails

    var body: some View {
        ForEach(resource.nodeSections) { section in
            DetailHeading(title: section.title)
            ResourceDetailRows(rows: section.rows)
        }
        if !node.conditions.isEmpty {
            DetailHeading(title: "Conditions")
            ForEach(node.conditions.indices, id: \.self) { index in
                let condition = node.conditions[index]
                HStack {
                    Text(condition.label).font(SBFont.ui(13))
                    Spacer()
                    Text(condition.value).font(SBFont.ui(13, .semibold))
                        .foregroundStyle(conditionColor(condition))
                }
                if let reason = node.conditionReasons[condition.label] {
                    Text(reason).foregroundStyle(theme.textSecondary.color).font(SBFont.ui(13))
                }
            }
        }
        if !node.capacity.isEmpty {
            DetailHeading(title: "Capacity")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Resource")
                    Text("Capacity")
                    Text("Allocatable")
                }
                .font(SBFont.ui(12, .semibold))
                .foregroundStyle(theme.textSecondary.color)
                ForEach(node.capacity, id: \.resource) { row in
                    GridRow {
                        Text(row.resource).frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.total)
                        Text(row.allocatable)
                    }
                    .font(SBFont.ui(13))
                    .textSelection(.enabled)
                }
            }
        }
    }

    private func conditionColor(_ condition: KubernetesPodDetails.Row) -> Color {
        guard condition.value == "True" || condition.value == "False" else { return theme.ansiYellow.color }
        let healthy = (condition.label == "Ready") == (condition.value == "True")
        return healthy ? theme.accent.color : theme.ansiRed.color
    }
}

private struct DetailHeading: View {
    @Environment(\.theme) private var theme
    let title: String

    var body: some View {
        Text(title).font(SBFont.ui(15, .semibold)).padding(.top, 6)
        Divider1(theme.border)
    }
}

private struct ResourceMetadata: View {
    let labels: [String: String]
    let annotations: [String]

    var body: some View {
        if !labels.isEmpty {
            MetadataGroup(title: "Labels", values: labels.keys.sorted().map { $0 + "=" + (labels[$0] ?? "") })
        }
        MetadataGroup(title: "Annotations", values: annotations)
    }
}

private struct MetadataGroup: View {
    @Environment(\.theme) private var theme
    let title: String
    let values: [String]
    @State private var expanded = false

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 10)
                    Text(title)
                }
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 124, alignment: .leading)
                Text(String(values.count)).monospacedDigit()
                Spacer()
            }
            .font(SBFont.ui(13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(values.isEmpty)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        if expanded {
            ForEach(values.indices, id: \.self) { index in
                Text(verbatim: values[index]).font(SBFont.ui(13)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)
            }
        }
    }
}

private struct ResourceDetailRows: View {
    @Environment(\.theme) private var theme
    let rows: [KubernetesPodDetails.Row]
    var age: String? = nil

    private func displayValue(_ row: KubernetesPodDetails.Row) -> String {
        guard row.label == "Created", let age, let date = KubernetesResource.date(row.value) else { return row.value }
        return age + " ago · " + date.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        ForEach(rows.indices, id: \.self) { index in
            let row = rows[index]
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.label).font(SBFont.ui(13, .medium))
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 124, alignment: .leading)
                Text(verbatim: displayValue(row)).font(SBFont.ui(13))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct NetworkDetails: View {
    @Environment(\.theme) private var theme
    let resource: KubernetesResource
    let model: KubernetesBrowser
    let openLogs: (KubernetesResource, String?) -> Void
    @State private var endpoints: [KubernetesResource.Endpoint]?
    @State private var error: String?
    @State private var actionTarget: KubernetesResource.Endpoint?

    var body: some View {
        if resource.kind == .ingresses {
            DetailHeading(title: "Backends")
            if resource.backends.isEmpty { Text("No service backends") }
            ForEach(resource.backends.indices, id: \.self) { index in
                let backend = resource.backends[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text(backend.path).foregroundStyle(theme.textSecondary.color)
                    Button {
                        model.openRelated(.services, name: backend.name, namespace: resource.namespace)
                    } label: {
                        Label(backend.name + ":" + backend.port, systemImage: "arrow.right")
                            .foregroundStyle(theme.ansiBlue.color)
                    }
                    .buttonStyle(.plain)
                    .help("Open service " + backend.name)
                    .onHover { ($0 ? NSCursor.pointingHand : NSCursor.arrow).set() }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                DetailHeading(title: "Endpoints")
                if let error {
                    Text(error).foregroundStyle(theme.textSecondary.color)
                } else if let endpoints {
                    if endpoints.isEmpty { Text("No endpoints") }
                    ForEach(endpoints.indices, id: \.self) { index in
                        endpointRow(endpoints[index])
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .task(id: model.revision) {
                guard let client = model.client, let context = model.context else { return }
                do {
                    let result = try await client.endpoints(service: resource, context: context.name)
                    guard !Task.isCancelled else { return }
                    endpoints = result
                    error = nil
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func endpointRow(_ endpoint: KubernetesResource.Endpoint) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let target = endpoint.podTarget {
                    Button(target.name) { model.openPod(target) }
                        .buttonStyle(.plain).foregroundStyle(theme.ansiBlue.color)
                        .help("Open pod " + target.name)
                        .onHover { ($0 ? NSCursor.pointingHand : NSCursor.arrow).set() }
                }
                Text([endpoint.address, endpoint.port].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer()
            let status = endpoint.ready.map { $0 ? "Ready" : "Not ready" } ?? "Unknown"
            Text(status).foregroundStyle(endpoint.ready == true ? theme.accent.color :
                endpoint.ready == false ? theme.ansiYellow.color : theme.textSecondary.color)
            if let target = endpoint.podTarget {
                Button { actionTarget = endpoint } label: { Image(systemName: "ellipsis") }
                    .buttonStyle(IconButtonStyle(theme: theme, highlightsOnHover: true))
                    .help("Pod actions")
                    .popover(isPresented: Binding(get: { actionTarget == endpoint },
                                                  set: { if !$0 { actionTarget = nil } })) {
                        EndpointActions(target: target, model: model, openLogs: openLogs)
                            .frame(width: 220, alignment: .leading)
                            .padding(14).foregroundStyle(theme.text.color)
                    }
            }
        }
        .font(SBFont.ui(13))
    }
}

private struct EndpointActions: View {
    @Environment(\.theme) private var theme
    let target: KubernetesResource.PodTarget
    let model: KubernetesBrowser
    let openLogs: (KubernetesResource, String?) -> Void
    @State private var pod: KubernetesResource?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error {
                Text(error)
            } else if let pod {
                ForEach(pod.containers, id: \.self) { name in
                    Button("Logs · " + name) {
                        dismiss()
                        openLogs(pod, name)
                    }
                }
                Button("Forward Port…") {
                    dismiss()
                    model.portPod = pod
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .buttonStyle(SecondaryButtonStyle(theme: theme))
        .task(id: target) {
            guard let client = model.client, let context = model.context else { return }
            do {
                let pods = try await client.resources(.pods, context: context.name, namespace: target.namespace)
                guard !Task.isCancelled else { return }
                pod = pods.first(where: target.matches)
                if pod == nil { error = KubernetesError.replacedPod.localizedDescription }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct DeploymentRevisions: View {
    @Environment(\.theme) private var theme
    let resource: KubernetesResource
    let model: KubernetesBrowser
    @State private var revisions: [KubernetesResource]?
    @State private var error: String?

    var body: some View {
        Text("Revisions").font(SBFont.ui(15, .semibold))
            .task(id: model.revision) { await load() }
        Divider1(theme.border)
        if let error {
            Text(error).foregroundStyle(theme.textSecondary.color)
        } else if let revisions {
            if revisions.isEmpty { Text("No ReplicaSets") }
            ForEach(revisions) { revision in
                Button {
                    model.openRelated(.replicaSets, name: revision.name, namespace: revision.namespace, uid: revision.id)
                } label: {
                    HStack {
                        Text(revision.revision.map { "#\($0)" } ?? "—").font(SBFont.ui(13, .semibold))
                        VStack(alignment: .leading) {
                            Text(revision.name).foregroundStyle(theme.ansiBlue.color)
                            if !revision.revisionSummary.isEmpty {
                                Text(revision.revisionSummary).foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        Spacer()
                        Text(revision.status)
                        Text(revision.age).foregroundStyle(theme.textSecondary.color)
                    }.font(SBFont.ui(13)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { ($0 ? NSCursor.pointingHand : NSCursor.arrow).set() }
                if resource.canRollback(to: revision) {
                    Button("Compare & Roll Back…") { model.maintenance = .rollback(resource, revision) }
                        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 27))
                        .disabled(model.maintenanceRunning)
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func load() async {
        guard let client = model.client, let context = model.context else { return }
        do {
            let rows = try await client.relatedResources(resource, context: context.name, kind: .replicaSets)
            guard !Task.isCancelled else { return }
            revisions = rows.sorted { ($0.revision ?? -1) > ($1.revision ?? -1) }
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct ControllerPods: View {
    @Environment(\.theme) private var theme
    let resource: KubernetesResource
    let model: KubernetesBrowser
    @State private var pods: [KubernetesResource]?
    @State private var nodes: [String] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(resource.kind == .daemonSets ? "Pods by node" : "Pods")
                .font(SBFont.ui(15, .semibold))
            Divider1(theme.border)
            if let error {
                Text(error).foregroundStyle(theme.textSecondary.color)
            } else if let pods {
                if pods.isEmpty { Text("No pods") }
                let counts = Dictionary(grouping: pods, by: \.status).mapValues(\.count)
                Text(counts.keys.sorted().map { "\($0) · \(counts[$0] ?? 0)" }.joined(separator: "   "))
                    .foregroundStyle(theme.textSecondary.color)
                ForEach(pods) { pod in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Button(pod.name) {
                                model.openPod(.init(namespace: pod.namespace, name: pod.name, uid: pod.id))
                            }
                            .buttonStyle(.plain).foregroundStyle(theme.ansiBlue.color)
                            Spacer()
                            Text(pod.isUnhealthy ? pod.status + " · Not ready" : pod.status)
                                .foregroundStyle(pod.isUnhealthy ? theme.ansiYellow.color : theme.accent.color)
                        }
                        Text([pod.node, pod.namespace, pod.ready + " ready", pod.cpu, pod.memory]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(theme.textSecondary.color)
                    }.font(SBFont.ui(13))
                    Divider1(theme.border)
                }
                let assigned = Set(pods.map(\.node))
                let missing = nodes.filter { !assigned.contains($0) }
                if !missing.isEmpty {
                    Text("Nodes without a pod").font(SBFont.ui(13, .semibold))
                    Text(missing.joined(separator: ", ")).foregroundStyle(theme.textSecondary.color)
                    Text("Scheduling rules may exclude some nodes.").foregroundStyle(theme.textSecondary.color)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: model.revision) {
            guard let client = model.client, let context = model.context else { return }
            do {
                let rows = try await client.relatedResources(resource, context: context.name, kind: .pods)
                guard !Task.isCancelled else { return }
                pods = rows
                error = nil
                if resource.kind == .daemonSets {
                    let inventory = try? await client.resources(.nodes, context: context.name, namespace: nil)
                    guard !Task.isCancelled else { return }
                    nodes = inventory?.map(\.name) ?? []
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
