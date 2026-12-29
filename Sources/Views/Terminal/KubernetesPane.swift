import SwiftUI

struct KubernetesPane: View {
    @Environment(\.theme) private var theme
    @Bindable var model: KubernetesBrowser
    let openShell: (KubernetesCommand, String) -> Void
    let settings: () -> Void
    @State private var showForwards = false
    @State private var customNamespace = ""
    @State private var choosingNamespace = false

    var body: some View {
        HStack(spacing: 0) {
            if let client = model.client, let context = model.context {
                VStack(spacing: 0) {
                    toolbar(context)
                    Divider()
                    if model.showsDashboard {
                        KubernetesDashboardView(model: model)
                    } else if let resource = model.selected, resource.kind == .pods {
                        KubernetesActions(model: model, resource: resource, openShell: openShell)
                            .id(resource.id)
                        Divider()
                        PodDetailsView(client: client, context: context.name, pod: resource, revision: model.revision)
                            .id(resource.id)
                    } else {
                        listing
                        if let resource = model.selected {
                            Divider()
                            KubernetesActions(model: model, resource: resource, openShell: openShell)
                                .id(resource.id)
                        }
                    }
                }
            } else if let error = model.error {
                VStack(spacing: 12) {
                    Text(error)
                    Button("Session Settings…", action: settings)
                        .buttonStyle(SecondaryButtonStyle(theme: theme))
                }
            } else {
                ProgressView("Opening kubeconfig…")
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(theme.text.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.chrome.color)
        .alert("Kubernetes", isPresented: Binding(get: { model.operationError != nil },
                                                  set: { if !$0 { model.operationError = nil } })) {
            Button("OK") { model.operationError = nil }
        } message: { Text(model.operationError ?? "") }
    }

    private func toolbar(_ context: KubernetesContext) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text(context.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).help(context.server)
                Text(model.showsDashboard ? "Dashboard" : model.kind.title)
                    .foregroundStyle(theme.textSecondary.color).lineLimit(1)
                Spacer()
                if model.showsDashboard {
                    if let date = model.updatedAt {
                        Text(date, style: .time).foregroundStyle(theme.textSecondary.color)
                    }
                } else if model.kind.namespaced {
                    Menu {
                        Button("All namespaces") { model.selectNamespace(nil) }
                        ForEach(model.namespaces, id: \.self) { name in
                            Button(name) { model.selectNamespace(name) }
                        }
                        Divider()
                        Button("Enter namespace…") {
                            customNamespace = model.namespace ?? ""
                            choosingNamespace = true
                        }
                    } label: {
                        Text(model.namespace ?? "All namespaces")
                    }
                    .fixedSize()
                    .popover(isPresented: $choosingNamespace) {
                        VStack(alignment: .leading) {
                            FormLabel("Namespace")
                            SBTextField(text: $customNamespace, placeholder: "default", font: SBFont.mono(13))
                            Button("Apply") {
                                model.selectNamespace(customNamespace.trimmingCharacters(in: .whitespaces))
                                choosingNamespace = false
                            }.disabled(customNamespace.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .padding(14).frame(width: 250)
                    }
                }
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle(theme: theme)).help("Refresh")
            }
            if !model.showsDashboard || !model.forwards.isEmpty {
                HStack {
                    if model.showsDashboard { Spacer() }
                    else if model.selected?.kind == .pods {
                        Button("Back to Pods") { model.selected = nil }
                            .buttonStyle(SecondaryButtonStyle(theme: theme))
                        Spacer()
                    } else {
                        SBTextField(text: $model.search, placeholder: "Search " + model.kind.title, font: .system(size: 14))
                    }
                    if !model.forwards.isEmpty {
                        Button("Ports (\(model.forwards.count))") { showForwards = true }
                            .buttonStyle(SecondaryButtonStyle(theme: theme))
                            .popover(isPresented: $showForwards) {
                                VStack(alignment: .leading, spacing: 10) {
                                    ForEach(model.forwards) { item in
                                        HStack {
                                            VStack(alignment: .leading) {
                                                Text(item.label)
                                                Text("127.0.0.1:\(item.local) → \(item.remote) · \(item.status)")
                                                    .foregroundStyle(theme.textSecondary.color)
                                            }
                                            Spacer()
                                            Button("Remove") { model.stop(item) }
                                        }
                                    }
                                }.padding(16).frame(width: 380)
                            }
                    }
                }
            }
        }.padding(14)
    }

    private var listing: some View {
        let rows = model.resources.filter { model.search.isEmpty ||
            $0.name.localizedCaseInsensitiveContains(model.search) ||
            $0.status.localizedCaseInsensitiveContains(model.search) }
        return VStack(spacing: 0) {
            if model.loading {
                ProgressView().controlSize(.small).padding(10)
            }
            if let error = model.error {
                Text(error).multilineTextAlignment(.center).padding(14)
            } else if rows.isEmpty && !model.loading {
                Text("No matching resources").foregroundStyle(theme.textSecondary.color).padding(14)
            }
            if !rows.isEmpty {
                GeometryReader { geometry in
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(spacing: 0) {
                            row(nil)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(theme.text.color)
                                .overlay(alignment: .bottom) { Divider1(theme.border) }
                            ForEach(rows) { resource in
                                Button { model.selected = resource } label: {
                                    row(resource)
                                        .background(model.selected == resource ? theme.selectedStrong.color : .clear)
                                        .overlay(alignment: .bottom) { Divider1(theme.border) }
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                        .frame(width: max(geometry.size.width, model.kind == .pods ? (model.namespace == nil ? 1230 : 1110) : 440))
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func row(_ resource: KubernetesResource?) -> some View {
        HStack(spacing: 8) {
            let name = resource?.name ?? "Name"
            Text(name)
                .truncationMode(.middle).help(name)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.kind.namespaced && model.namespace == nil {
                column(resource?.namespace, "Namespace", width: 112)
                    .foregroundStyle(resource == nil ? theme.text.color : theme.accent.color)
            }
            if let resource, resource.kind == .pods {
                HStack(spacing: 6) {
                    StatusDot(color: podColor(resource, theme: theme))
                    Text(resource.status)
                        .foregroundStyle(podColor(resource, theme: theme))
                }
                .frame(width: 144, alignment: .leading)
                .help(resource.status)
            } else {
                column(resource?.status, "Status", width: 144)
            }
            if model.kind == .pods {
                column(resource?.ready, "Ready", width: 50)
                column(resource?.restarts, "Restarts", width: 58)
                column(resource?.cpu, "CPU", width: 64)
                column(resource?.memory, "Memory", width: 78)
                column(resource?.node, "Node", width: 110)
                column(resource?.controller, "Controlled by", width: 148)
                column(resource?.qos, "QoS", width: 88)
            }
            column(resource?.age, "Age", width: 52)
        }
        .lineLimit(1)
        .monospacedDigit()
        .padding(.horizontal, 8).frame(height: resource == nil ? 42 : 36)
    }

    private func column(_ value: String?, _ heading: String, width: CGFloat) -> some View {
        let text = value == "" ? "—" : value ?? heading
        return Text(text).frame(width: width, alignment: .leading).help(text)
    }

}

private func podColor(_ pod: KubernetesResource, theme: Theme) -> Color {
    switch pod.status {
    case "Running":
        return (pod.ready == "\(pod.containers.count)/\(pod.containers.count)" ? theme.accent : theme.ansiYellow).color
    case "Succeeded", "Completed": return theme.ansiBlue.color
    case "Pending", "ContainerCreating", "PodInitializing": return theme.ansiYellow.color
    case "Unknown", "Terminating": return theme.textSecondary.color
    default: return theme.ansiRed.color
    }
}


struct KubernetesNavigation: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser

    var body: some View {
        if let client = model.client {
            navigation(client).font(.system(size: 14)).foregroundStyle(theme.text.color)
        }
        else if model.loading { ProgressView().controlSize(.small) }
    }

    private func navigation(_ client: KubernetesClient) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                Text("Clusters").font(.system(size: 13, weight: .medium)).foregroundStyle(theme.textSecondary.color).padding(.bottom, 5)
                ForEach(Set(client.contexts.map(\.cluster)).sorted(), id: \.self) { cluster in
                    Label(cluster, systemImage: "shippingbox")
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1).help(cluster)
                        .padding(.top, 6)
                    ForEach(client.contexts.filter { $0.cluster == cluster }) { context in
                        navRow(context.name, selected: context == model.context) {
                            model.selectContext(context)
                        }.padding(.leading, 14)
                    }
                }
                Divider().padding(.vertical, 10)
                navRow("Dashboard", selected: model.showsDashboard) { model.showDashboard() }
                Text("Resources").font(.system(size: 13, weight: .medium)).foregroundStyle(theme.textSecondary.color).padding(.top, 10).padding(.bottom, 5)
                ForEach(KubernetesKind.allCases) { kind in
                    navRow(kind.title, selected: !model.showsDashboard && kind == model.kind) { model.selectKind(kind) }
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private func navRow(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 14, weight: selected ? .medium : .regular))
                .foregroundStyle(theme.text.color).lineLimit(1)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
                .background(selected ? theme.selectedStrong.color : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
    }

}

private struct KubernetesActions: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    let resource: KubernetesResource
    let openShell: (KubernetesCommand, String) -> Void
    @State private var container = ""
    @State private var showLogs = false
    @State private var showPort = false
    @State private var local = "8080"
    @State private var remote = ""
    @State private var shell = "/bin/sh"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(resource.name).font(.system(size: 14, weight: .medium)).textSelection(.enabled)
                Spacer()
                Button { model.selected = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(theme: theme))
            }
            HStack(spacing: 6) {
                if resource.kind == .pods { StatusDot(color: podColor(resource, theme: theme)) }
                Text([resource.namespace, resource.status, resource.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(3).textSelection(.enabled)
            }
            HStack {
                if resource.kind == .pods {
                    if resource.containers.count > 1 {
                        Picker("Container", selection: $container) {
                            ForEach(resource.containers, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().frame(maxWidth: 170)
                    }
                    Button("Logs") { showLogs = true }
                        .popover(isPresented: $showLogs) {
                            if let client = model.client, let context = model.context {
                                KubernetesLogs(client: client, context: context.name, pod: resource,
                                               container: container.isEmpty ? nil : container)
                            }
                        }
                    Button("Shell", action: startShell)
                }
                if resource.kind == .pods || resource.kind == .services {
                    Button("Forward Port…") { showPort = true }
                        .popover(isPresented: $showPort) { portForm }
                }
            }
            .buttonStyle(SecondaryButtonStyle(theme: theme))
        }
        .padding(14)
        .onAppear {
            container = resource.containers.first ?? ""
            remote = resource.ports.first.map(String.init) ?? ""
        }
    }

    private func startShell() {
        guard let client = model.client, let context = model.context else { return }
        do {
            let command = try client.shell(pod: resource, context: context.name,
                                           container: container.isEmpty ? nil : container, command: shell)
            openShell(command, "\(context.name) · \(resource.namespace)/\(resource.name)")
        } catch { model.operationError = error.localizedDescription }
    }

    private var portForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            FormField(label: "Local port · 127.0.0.1") {
                SBTextField(text: $local, placeholder: "8080", font: SBFont.mono(13))
            }
            FormField(label: "Remote port") {
                SBTextField(text: $remote, placeholder: "80", font: SBFont.mono(13))
            }
            Button("Start") {
                do {
                    try model.forward(resource, local: Int(local) ?? 0, remote: Int(remote) ?? 0)
                    showPort = false
                } catch { model.operationError = error.localizedDescription }
            }.buttonStyle(PrimaryButtonStyle(theme: theme))
        }
        .padding(16).frame(width: 250)
    }
}

private struct KubernetesLogs: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    let pod: KubernetesResource
    let container: String?
    @State private var text = ""
    @State private var previous = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(pod.name).font(.system(size: 14, weight: .medium))
                Spacer()
                Toggle("Previous container", isOn: $previous)
                Button("Refresh") { revision += 1 }
            }
            ScrollView {
                Text(verbatim: text).font(SBFont.mono(13)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16).frame(width: 620, height: 420)
        .foregroundStyle(theme.text.color)
        .task(id: "\(revision)-\(previous)") {
            text = "Loading…"
            do {
                let logs = try await client.logs(pod: pod, context: context, container: container, previous: previous)
                if !Task.isCancelled { text = logs.isEmpty ? "No logs" : logs }
            } catch {
                if !Task.isCancelled { text = error.localizedDescription }
            }
        }
    }
}
