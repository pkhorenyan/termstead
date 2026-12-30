import SwiftUI

struct PodDetailsView: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    let pod: KubernetesResource
    let revision: Int
    @State private var details: KubernetesPodDetails?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error {
                    Text(error).foregroundStyle(theme.ansiRed.color)
                } else if let details {
                    ForEach(details.sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(SBFont.ui(15, .semibold))
                            Divider1(theme.border)
                            ResourceDetailRows(rows: section.rows)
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
                Text("Metadata").font(SBFont.ui(15, .semibold))
                Divider1(theme.border)
                ResourceDetailRows(rows: metadata)
                if resource.kind == .ingresses || resource.kind == .services {
                    NetworkDetails(resource: resource, model: model, openLogs: openLogs)
                }
                if !resource.details.isEmpty {
                    Text(resource.kind.title).font(SBFont.ui(15, .semibold))
                    Divider1(theme.border)
                    ResourceDetailRows(rows: resource.details)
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
        rows.append(.init(label: "UID", value: resource.id))
        for key in resource.labels.keys.sorted() {
            rows.append(.init(label: "Label", value: "\(key)=\(resource.labels[key] ?? "")"))
        }
        return rows
    }
}

private struct ResourceDetailRows: View {
    @Environment(\.theme) private var theme
    let rows: [KubernetesPodDetails.Row]

    var body: some View {
        ForEach(rows.indices, id: \.self) { index in
            let row = rows[index]
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.label).font(SBFont.ui(13))
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 124, alignment: .leading)
                Text(verbatim: row.value).font(SBFont.ui(14))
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
            Text("Backends").font(SBFont.ui(15, .semibold))
            Divider1(theme.border)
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
                Text("Endpoints").font(SBFont.ui(15, .semibold))
                Divider1(theme.border)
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
