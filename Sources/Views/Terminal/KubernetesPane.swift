import SwiftUI

struct KubernetesPane: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: KubernetesBrowser
    let openShell: (KubernetesCommand, String) -> Void
    let settings: () -> Void
    @State private var hoveredID: String?
    @State private var actionPod: KubernetesResource?
    @State private var showForwards = false
    @State private var customNamespace = ""
    @State private var choosingNamespace = false

    private typealias Column = KubernetesColumn
    @State private var sortColumn: Column?
    @State private var ascending = true
    @State private var portPod: KubernetesResource?
    @State private var logs: LogTarget?
    @State private var logHeight: CGFloat = 240
    @State private var resizeStart: CGFloat?

    private struct LogTarget: Hashable {
        let pod: KubernetesResource
        let container: String?
    }

    @State private var widths: [Column: CGFloat] = [:]
    @State private var dragStart: CGFloat?

    private var columns: [Column] {
        if model.kind == .pods {
            return [.name, .status, .namespace, .cpu, .memory, .containers, .restarts, .controller, .node, .qos, .age]
        }
        return model.kind.namespaced && model.namespace == nil
            ? [.name, .namespace, .status, .age] : [.name, .status, .age]
    }

    private func width(_ column: Column) -> CGFloat {
        widths[column] ?? column.initialWidth
    }

    private var tableWidth: CGFloat {
        let extra = model.kind == .pods ? 3 * (22 + 8) : 0
        return columns.map(width).reduce(0, +) + CGFloat(16 + extra + (columns.count - 1) * 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let client = model.client, let context = model.context {
                VStack(spacing: 0) {
                    toolbar(context)
                    Divider()
                    if model.showsDashboard {
                        KubernetesDashboardView(model: model)
                    } else {
                        listing
                    }
                }
                .overlay(alignment: .trailing) {
                    if let resource = model.selected {
                        details(resource, client: client, context: context)
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    }
                }
                .clipped()
                .animation(.easeInOut(duration: 0.22), value: model.selected != nil)
                if let logs {
                    logPanel(logs, client: client, context: context)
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
        .font(.system(size: 13))
        .foregroundStyle(theme.text.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.chrome.color)
        .overlay {
            if let portPod {
                Color.black.opacity(0.35).onTapGesture { self.portPod = nil }
                VStack(alignment: .trailing, spacing: 0) {
                    PortForm(model: model, resource: portPod) { self.portPod = nil }
                    Button("Close") { self.portPod = nil }.keyboardShortcut(.cancelAction)
                        .padding([.bottom, .trailing], 16)
                }
                .foregroundStyle(theme.text.color)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(radius: 12)
            }
        }
        .onChange(of: model.context) { logs = nil }
        .onChange(of: model.kind) { sortColumn = nil }
        .task(id: model.autoRefresh) { await model.refreshWhileVisible() }
        .alert("Kubernetes", isPresented: Binding(get: { model.operationError != nil },
                                                  set: { if !$0 { model.operationError = nil } })) {
            Button("OK") { model.operationError = nil }
        } message: { Text(model.operationError ?? "") }
    }

    private func openLogs(_ pod: KubernetesResource, _ container: String?) {
        actionPod = nil
        logs = LogTarget(pod: pod, container: container)
    }

    private func logPanel(_ target: LogTarget, client: KubernetesClient, context: KubernetesContext) -> some View {
        VStack(spacing: 0) {
            Divider1(theme.borderStrong)
                .frame(height: 8)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { NSCursor.resizeUpDown.push() }
                    else { NSCursor.pop() }
                }
                .gesture(DragGesture(coordinateSpace: .global)
                    .onChanged { gesture in
                        let start = resizeStart ?? logHeight
                        resizeStart = start
                        logHeight = min(520, max(160, start - gesture.translation.height))
                    }
                    .onEnded { _ in resizeStart = nil })
            KubernetesLogs(client: client, context: context.name, pod: target.pod,
                           container: target.container, close: { logs = nil })
                .id(target)
        }
        .frame(height: logHeight)
        .background(theme.chrome.color)
    }

    private func details(_ resource: KubernetesResource, client: KubernetesClient,
                         context: KubernetesContext) -> some View {
        VStack(spacing: 0) {
            KubernetesActions(model: model, resource: resource, openShell: openShell, openLogs: openLogs)
            Divider1(theme.border)
            if resource.kind == .pods {
                PodDetailsView(client: client, context: context.name, pod: resource, revision: model.revision)
            } else {
                ResourceDetailsView(resource: resource)
            }
        }
        .id(resource.id)
        .frame(maxWidth: 480, maxHeight: .infinity, alignment: .top)
        .background(theme.chrome.color)
        .overlay(alignment: .leading) { Divider1(theme.borderStrong, vertical: true) }
        .shadow(color: .black.opacity(0.24), radius: 12, x: -5)
        .onExitCommand { model.selected = nil }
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
                Button { model.autoRefresh.toggle() } label: {
                    Image(systemName: "timer")
                        .foregroundStyle(model.autoRefresh ? theme.accent.color : theme.textSecondary.color)
                }
                .buttonStyle(IconButtonStyle(theme: theme))
                .help(model.autoRefresh ? "Stop auto-refresh" : "Auto-refresh every 30 seconds")
                .accessibilityLabel("Auto-refresh every 30 seconds")
                .accessibilityValue(model.autoRefresh ? "On" : "Off")
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle(theme: theme)).help("Refresh")
            }
            if !model.showsDashboard || !model.forwards.isEmpty {
                HStack {
                    if model.showsDashboard { Spacer() }
                    else {
                        SBTextField(text: $model.search, placeholder: "Search " + model.kind.title, font: .system(size: 13))
                    }
                    if !model.checkedPods.isEmpty {
                        Button("Copy names (\(model.checkedPods.count))") {
                            let names = model.resources.filter { model.checkedPods.contains($0.id) }
                                .map { "\($0.namespace)/\($0.name)" }
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
                        }.buttonStyle(SecondaryButtonStyle(theme: theme))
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
        let filtered = model.resources.filter { model.search.isEmpty ||
            $0.name.localizedCaseInsensitiveContains(model.search) ||
            $0.status.localizedCaseInsensitiveContains(model.search) }
        let rows = sortColumn?.sorted(filtered, ascending: ascending) ?? filtered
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
                            tableRow(nil, visible: rows)
                            ForEach(rows) { resource in
                                tableRow(resource, visible: rows)
                                    .onHover { inside in
                                        if inside { hoveredID = resource.id }
                                        else if hoveredID == resource.id { hoveredID = nil }
                                    }
                            }
                        }
                        .frame(width: max(geometry.size.width, tableWidth))
                        .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true, includesHorizontal: true))
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func tableRow(_ resource: KubernetesResource?, visible: [KubernetesResource]) -> some View {
        let selected = resource != nil && model.selected == resource
        let highlighted = resource != nil && hoveredID == resource?.id
        return HStack(spacing: 8) {
            if model.kind == .pods {
                checkbox(resource, visible: visible)
            }
            if let resource {
                Button { model.selected = resource } label: {
                    fields(resource).contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else {
                fields(nil)
            }
            if model.kind == .pods {
                if let resource {
                    Button { actionPod = resource } label: { Image(systemName: "ellipsis") }
                        .buttonStyle(IconButtonStyle(theme: theme))
                        .help("Pod actions")
                        .popover(isPresented: Binding(get: { actionPod?.id == resource.id },
                                                      set: { if !$0 { actionPod = nil } })) {
                            KubernetesActions(model: model, resource: resource, openShell: openShell, openLogs: openLogs,
                                              dismiss: { actionPod = nil })
                                .frame(width: 350)
                                .foregroundStyle(theme.text.color)
                        }
                } else {
                    Color.clear.frame(width: 22)
                }
            }
        }
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .contextMenu {
            if let resource, resource.kind == .pods {
                Button("Details") { model.selected = resource }
                Divider()
                if resource.containers.count > 1 {
                    Menu("Logs") {
                        ForEach(resource.containers, id: \.self) { name in
                            Button(name) { openLogs(resource, name) }
                        }
                    }
                    Menu("Shell") {
                        ForEach(resource.containers, id: \.self) { name in
                            Button(name) { openPodShell(model, resource, container: name, openShell: openShell) }
                        }
                    }
                } else {
                    Button("Logs") { openLogs(resource, resource.containers.first) }
                    Button("Shell") { openPodShell(model, resource, container: resource.containers.first, openShell: openShell) }
                }
                Button("Forward Port…") { portPod = resource }
            }
        }
        .frame(height: resource == nil ? 40 : 35)
        .background(selected ? theme.selectedStrong.color : highlighted ? theme.selected.color : .clear)
        .overlay(alignment: .bottom) { Divider1(theme.border) }
    }

    private func checkbox(_ resource: KubernetesResource?, visible: [KubernetesResource]) -> some View {
        let checked = resource.map { model.checkedPods.contains($0.id) }
            ?? visible.allSatisfy { model.checkedPods.contains($0.id) }
        return Button {
            let ids = resource.map { [$0.id] } ?? visible.map(\.id)
            if checked { model.checkedPods.subtract(ids) }
            else { model.checkedPods.formUnion(ids) }
        } label: {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? theme.accent.color : theme.textSecondary.color)
                .frame(width: 22, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(resource.map { "Select " + $0.name } ?? "Select visible pods")
        .accessibilityValue(checked ? "Selected" : "Not selected")
    }

    private func fields(_ resource: KubernetesResource?) -> some View {
        HStack(spacing: 8) {
            ForEach(columns, id: \.self) { column in
                cell(column, resource)
                    .frame(width: width(column), alignment: .leading)
                    .overlay(alignment: .trailing) {
                        if resource == nil { resizeHandle(column) }
                    }
                if column == .name && model.kind == .pods {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(resource?.warning == nil ? theme.textFaint.color : theme.ansiYellow.color)
                        .opacity(resource == nil || resource?.warning != nil ? 1 : 0)
                        .help(resource?.warning ?? "Warnings")
                        .frame(width: 22)
                }
            }
        }
        .lineLimit(1)
        .font(SBFont.ui(13, resource == nil ? .medium : .regular))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func cell(_ column: Column, _ resource: KubernetesResource?) -> some View {
        if let resource {
            switch column {
            case .name: Text(resource.name).truncationMode(.middle).help(resource.name)
            case .namespace:
                text(resource.namespace).foregroundStyle(model.kind == .pods ? theme.accent.color : theme.text.color)
            case .cpu: text(resource.cpu)
            case .memory: text(resource.memory)
            case .containers: containers(resource)
            case .restarts: text(resource.restarts)
            case .controller: text(resource.controller)
            case .node: text(resource.node)
            case .qos: text(resource.qos)
            case .status:
                if resource.kind == .pods {
                    HStack(spacing: 6) {
                        StatusDot(color: podColor(resource, theme: theme))
                        Text(resource.status).foregroundStyle(podColor(resource, theme: theme))
                    }
                    .help(resource.status)
                } else {
                    text(resource.status)
                }
            case .age: text(resource.age)
            }
        } else {
            Button {
                ascending = sortColumn != column || !ascending
                sortColumn = column
            } label: {
                HStack(spacing: 3) {
                    Text(column.rawValue)
                    if sortColumn == column {
                        Image(systemName: ascending ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(theme.accent.color)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(sortColumn == column ? (ascending ? "Ascending" : "Descending") : "Unsorted")
        }
    }

    private func resizeHandle(_ column: Column) -> some View {
        Rectangle()
            .fill(theme.border.color)
            .frame(width: 1, height: 20)
            .frame(width: 10, height: 40)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() }
                else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { gesture in
                    let start = dragStart ?? width(column)
                    dragStart = start
                    widths[column] = max(48, min(800, start + gesture.translation.width))
                }
                .onEnded { _ in dragStart = nil })
            .offset(x: 4)
    }

    @ViewBuilder
    private func containers(_ resource: KubernetesResource?) -> some View {
        if let resource {
            HStack(spacing: 3) {
                ForEach(resource.containers.prefix(6), id: \.self) { name in
                    let ready = resource.containerReadiness[name]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(ready == nil ? theme.textFaint.color : ready == true ? theme.accent.color : theme.ansiYellow.color)
                        .frame(width: 8, height: 8)
                        .help(name + (ready == true ? " · Ready" : " · Not ready"))
                }
                if resource.containers.count > 6 { Text("+\(resource.containers.count - 6)") }
            }
            .help(resource.ready + " ready")
            .accessibilityLabel(resource.ready + " containers ready")
        }
    }

    private func text(_ value: String?) -> some View {
        let text = value.flatMap { $0.isEmpty ? nil : $0 } ?? "—"
        return Text(text).help(text)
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
            navigation(client).font(.system(size: 13)).foregroundStyle(theme.text.color)
        }
        else if model.loading { ProgressView().controlSize(.small) }
    }

    private func navigation(_ client: KubernetesClient) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                Text("Clusters").font(.system(size: 13, weight: .medium)).foregroundStyle(theme.textSecondary.color).padding(.bottom, 5)
                ForEach(Set(client.contexts.map(\.cluster)).sorted(), id: \.self) { cluster in
                    Label(cluster, systemImage: "shippingbox")
                        .font(.system(size: 13, weight: .medium))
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
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
    }

    private func navRow(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 13, weight: selected ? .medium : .regular))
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
    let openLogs: (KubernetesResource, String?) -> Void
    var dismiss: (() -> Void)? = nil
    @State private var container = ""
    @State private var showPort = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(resource.name).font(SBFont.ui(13, .semibold)).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle).help(resource.name)
                if dismiss != nil {
                    Button("Details") { dismiss?(); model.selected = resource }
                }
                Spacer()
                Button { if let dismiss { dismiss() } else { model.selected = nil } } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(theme: theme))
                    .accessibilityLabel("Close details")
                    .help("Close details")
            }
            HStack(spacing: 6) {
                if resource.kind == .pods { StatusDot(color: podColor(resource, theme: theme)) }
                Text([resource.namespace, resource.status, resource.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(3).textSelection(.enabled)
            }
            if let target = resource.podTarget {
                Button("Open Pod") { model.openPod(target) }
                    .buttonStyle(SecondaryButtonStyle(theme: theme))
            }
            if resource.kind == .pods && resource.containers.count > 1 {
                Picker(selection: $container) {
                    ForEach(resource.containers, id: \.self) { Text($0).tag($0) }
                } label: {
                    Label("Container", systemImage: "shippingbox")
                }
            }
            HStack {
                if resource.kind == .pods {
                    Button {
                        openLogs(resource, container.isEmpty ? nil : container)
                    } label: {
                        Label("Logs", systemImage: "doc.text")
                    }
                    Button {
                        openPodShell(model, resource, container: container.isEmpty ? nil : container, openShell: openShell)
                    } label: {
                        Label("Shell", systemImage: "terminal")
                    }
                }
                if resource.kind == .pods || resource.kind == .services {
                    Button { showPort = true } label: {
                        Label("Forward Port…", systemImage: "arrow.left.arrow.right")
                    }
                        .popover(isPresented: $showPort) { PortForm(model: model, resource: resource) { showPort = false } }
                }
            }
            .buttonStyle(SecondaryButtonStyle(theme: theme))
        }
        .padding(14)
        .onAppear {
            container = resource.containers.first ?? ""
        }
    }
}

@MainActor
private func openPodShell(_ model: KubernetesBrowser, _ resource: KubernetesResource, container: String?,
                          openShell: (KubernetesCommand, String) -> Void) {
    guard let client = model.client, let context = model.context else { return }
    do {
        let command = try client.shell(pod: resource, context: context.name, container: container, command: "/bin/sh")
        openShell(command, "\(context.name) · \(resource.namespace)/\(resource.name)")
    } catch { model.operationError = error.localizedDescription }
}

private struct PortForm: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    let resource: KubernetesResource
    let dismiss: () -> Void
    @State private var local = "8080"
    @State private var remote = ""

    var body: some View {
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
                    dismiss()
                } catch { model.operationError = error.localizedDescription }
            }.buttonStyle(PrimaryButtonStyle(theme: theme))
        }
        .padding(16).frame(width: 250)
        .onAppear { remote = resource.ports.first.map(String.init) ?? "" }
    }
}

private struct KubernetesLogs: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    let pod: KubernetesResource
    let container: String?
    let close: () -> Void
    @State private var text = ""
    @State private var previous = false
    @State private var live = false
    @State private var paused = false
    @State private var search = ""
    @State private var revision = 0
    @State private var message: String?

    private var filteredText: String {
        guard !search.isEmpty else { return text }
        return text.components(separatedBy: "\n").filter {
            $0.localizedCaseInsensitiveContains(search)
        }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label([pod.name, container].compactMap { $0 }.joined(separator: " / "), systemImage: "doc.text")
                    .font(SBFont.ui(13, .semibold)).lineLimit(1).help(pod.namespace + "/" + pod.name)
                Spacer()
                Toggle("Previous container", isOn: $previous)
                    .onChange(of: previous) { live = false; paused = false }
                Button(live ? "Pause" : paused ? "Resume" : "Live") {
                    paused = live
                    live.toggle()
                }.disabled(previous)
                Button("Refresh") { paused = false; revision += 1 }
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(theme: theme))
                    .help("Close logs").accessibilityLabel("Close logs")
            }
            SBTextField(text: $search, placeholder: "Filter log lines", font: .system(size: 13))
            if let message {
                Text(message).foregroundStyle(theme.textSecondary.color)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(verbatim: filteredText).font(SBFont.mono(13)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                        .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
                }
                .onChange(of: text) {
                    if live && search.isEmpty { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 10)
        .foregroundStyle(theme.text.color)
        .task(id: "\(revision)-\(previous)-\(live)") {
            if paused { message = "Paused"; return }
            text = ""
            message = "Loading…"
            do {
                if live {
                    let stream = try client.followLogs(pod: pod, context: context, container: container)
                    for try await chunk in stream {
                        guard !Task.isCancelled else { return }
                        message = nil
                        text += chunk
                        if text.utf8.count > 1_048_576 {
                            text = String(decoding: text.utf8.suffix(786_432), as: UTF8.self)
                        }
                    }
                    if !Task.isCancelled { message = "Stream ended" }
                } else {
                    let logs = try await client.logs(pod: pod, context: context, container: container, previous: previous)
                    guard !Task.isCancelled else { return }
                    text = logs
                    message = logs.isEmpty ? "No logs" : nil
                }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}

private extension KubernetesColumn {
    var initialWidth: CGFloat {
        switch self {
        case .name: 160
        case .namespace, .node: 125
        case .cpu: 64
        case .memory: 82
        case .containers: 82
        case .restarts: 68
        case .controller: 128
        case .qos: 80
        case .status: 130
        case .age: 54
        }
    }
}
