import SwiftUI
import SwiftTerm

struct KubernetesPane: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: KubernetesBrowser
    var visible = true
    let openShell: (KubernetesCommand, String) -> Void
    let settings: () -> Void
    @State private var customNamespace = ""
    @State private var choosingNamespace = false

    private typealias Column = KubernetesColumn
    @State private var sortColumn: Column?
    @State private var ascending = true
    @State private var logWidths: [UUID: CGFloat] = [:]
    @State private var logDrag: (target: KubernetesLogTab, shift: CGFloat, offset: CGFloat)?
    @State private var resizeStart: CGFloat?

    private struct RefreshScope: Equatable {
        let enabled: Bool
        let context: KubernetesContext?
        let namespace: String?
        let kind: KubernetesKind
        let overview: Bool
    }

    @State private var widths: [Column: CGFloat] = [:]
    @State private var dragStart: CGFloat?

    private var columns: [Column] {
        if model.kind == .pods {
            return [.name, .status, .namespace, .cpu, .memory, .containers, .restarts, .controller, .node, .qos, .age]
        }
        if model.kind.isController {
            let metrics: [Column]
            switch model.kind {
            case .jobs: metrics = [.desired, .active, .succeeded, .failed]
            case .cronJobs: metrics = [.schedule, .active, .lastRun]
            case .replicaSets: metrics = [.desired, .ready, .available]
            default: metrics = [.desired, .ready, .updated, .available]
            }
            let owner: [Column] = model.kind == .jobs || model.kind == .replicaSets ? [.controller] : []
            return [.name, .status, .namespace] + metrics + [.containers] + owner + [.age]
        }
        switch model.kind {
        case .nodes: return [.name, .cpu, .memory, .disk, .taints, .roles, .detail, .age, .status]
        case .services: return [.name, .status, .namespace, .address, .ports, .age]
        default: return model.kind.namespaced ? [.name, .status, .namespace, .detail, .age]
            : [.name, .status, .detail, .age]
        }
    }

    private func width(_ column: Column) -> CGFloat {
        if let width = widths[column] { return width }
        if model.kind == .nodes && column == .detail { return 124 }
        return column.initialWidth
    }

    private var tableWidth: CGFloat {
        let extra = model.kind == .pods || model.kind == .nodes ? 3 * (22 + 8) : 2 * (22 + 8)
        return columns.map(width).reduce(0, +) + CGFloat(16 + extra + (columns.count - 1) * 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let client = model.client, let context = model.context {
                VStack(spacing: 0) {
                    toolbar(context)
                    if let rollout = model.rollout, model.selected == nil {
                        rolloutBar(rollout)
                    }
                    Divider()
                    if model.showsDashboard {
                        KubernetesDashboardView(model: model)
                    } else {
                        listing
                    }
                }
                if !model.logTabs.isEmpty {
                    logPanel(client: client, context: context)
                }
            } else if model.needsKubectl {
                KubectlSetup(onReady: model.resumeAfterSetup)
                    .frame(maxWidth: 380)
                    .padding()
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
        .overlay(alignment: .trailing) {
            if let resource = model.selected, let client = model.client, let context = model.context {
                details(resource, client: client, context: context)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .clipped()
        .animation(.easeInOut(duration: 0.22), value: model.selected != nil)
        .font(SBFont.ui(13))
        .foregroundStyle(theme.text.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.chrome.color)
        .overlay {
            if let action = model.maintenance, let context = model.context {
                SwiftUI.Color.black.opacity(0.35).onTapGesture { model.dismissMaintenance() }
                MaintenanceConfirmation(model: model, action: action, context: context)
                    .id(action.resource.id)
            } else if let pod = model.pendingPodDeletion, let context = model.context {
                SwiftUI.Color.black.opacity(0.35).onTapGesture { model.pendingPodDeletion = nil }
                VStack(alignment: .leading, spacing: 14) {
                    Text("Delete Pod").font(SBFont.ui(16, .semibold))
                    Text(context.cluster + " · " + context.name).foregroundStyle(theme.textSecondary.color)
                    Text(pod.namespace + "/" + pod.name).textSelection(.enabled)
                    Text(pod.owner == nil
                         ? "This stops all containers. The pod has no controller and may not be recreated."
                         : "This stops all containers. The controller may create a replacement pod.")
                    HStack {
                        Spacer()
                        Button("Cancel") { model.pendingPodDeletion = nil }
                            .keyboardShortcut(.cancelAction)
                            .buttonStyle(SecondaryButtonStyle(theme: theme))
                        Button(role: .destructive) { model.deletePod(pod) } label: {
                            Label("Delete", systemImage: "trash")
                                .font(SBFont.ui(13, .semibold))
                                .foregroundStyle(theme.isDark ? theme.terminal.color : SwiftUI.Color.white)
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .background(theme.ansiRed.color, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20).frame(width: 410)
                .modifier(KubernetesDialogSurface())
            } else if let change = model.workloadChange, let context = model.context {
                SwiftUI.Color.black.opacity(0.35).onTapGesture { model.workloadChange = nil }
                WorkloadConfirmation(model: model, change: change, context: context)
                    .id(change.resource.id)
            } else if model.showForwards {
                SwiftUI.Color.black.opacity(0.35).onTapGesture { model.showForwards = false }
                VStack(alignment: .trailing, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(model.forwards) { item in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(item.label)
                                        Text("\(item.address) → \(String(item.remote))").monospacedDigit()
                                        Text(item.status).foregroundStyle(theme.textSecondary.color)
                                    }
                                    Spacer()
                                    if let url = item.browserURL {
                                        Button {
                                            if !NSWorkspace.shared.open(url) {
                                                model.operationError = "Could not open the local address in your browser."
                                            }
                                        } label: { Image(systemName: "arrow.up.right.square") }
                                        .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 30, height: 30),
                                                                     highlightsOnHover: true))
                                        .help("Open " + url.absoluteString + " in Browser")
                                        .accessibilityLabel("Open in Browser")
                                    }
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(item.address, forType: .string)
                                    } label: { Image(systemName: "doc.on.doc") }
                                    .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 30, height: 30),
                                                                 highlightsOnHover: true))
                                    .help("Copy local address")
                                    .accessibilityLabel("Copy local address")
                                    Button("Stop") { model.stop(item) }
                                        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 30, horizontalPadding: 8))
                                }
                            }
                        }
                        .padding(16)
                    }
                    .frame(width: 440, height: min(360, CGFloat(model.forwards.count) * 92 + 32))
                    Button("Close") { model.showForwards = false }.keyboardShortcut(.cancelAction)
                        .buttonStyle(SecondaryButtonStyle(theme: theme))
                        .padding([.bottom, .trailing], 16)
                }
                .modifier(KubernetesDialogSurface())
            } else if let portPod = model.portPod {
                SwiftUI.Color.black.opacity(0.35).onTapGesture { model.portPod = nil }
                VStack(alignment: .trailing, spacing: 0) {
                    PortForm(model: model, resource: portPod) { model.portPod = nil }
                    Button("Close") { model.portPod = nil }.keyboardShortcut(.cancelAction)
                        .padding([.bottom, .trailing], 16)
                }
                .foregroundStyle(theme.text.color)
                .modifier(KubernetesDialogSurface())
            }
        }
        .onChange(of: model.forwards.count) { if model.forwards.isEmpty { model.showForwards = false } }
        .onExitCommand { if visible { _ = model.dismissTopPanel() } }
        .onChange(of: model.context) {
            logWidths.removeAll()
            logDrag = nil
        }
        .onChange(of: model.kind) { sortColumn = nil }
        .task(id: RefreshScope(enabled: visible && model.autoRefresh, context: model.context,
                               namespace: model.namespace, kind: model.kind, overview: model.showsDashboard)) {
            guard visible else { return }
            await model.refreshWhileVisible()
        }
        .alert("Kubernetes", isPresented: Binding(get: { visible && model.operationError != nil },
                                                  set: { if !$0 { model.operationError = nil } })) {
            Button("OK") { model.operationError = nil }
        } message: { Text(model.operationError ?? "") }
    }

    private func openLogs(_ pod: KubernetesResource, _ container: String?) {
        openLogs(pod, container, previous: false)
    }

    private func openLogs(_ pod: KubernetesResource, _ container: String?, previous: Bool) {
        model.selected = nil
        if let existing = model.logTabs.first(where: {
            $0.pod.id == pod.id && $0.container == container && $0.previousOnly == previous
        }) {
            model.activeLog = existing
            return
        }
        let target = KubernetesLogTab(pod: pod, container: container, previousOnly: previous)
        model.logTabs.append(target)
        model.activeLog = target
    }

    private func closeLog(_ target: KubernetesLogTab) {
        guard let index = model.logTabs.firstIndex(where: { $0 === target }) else { return }
        model.logTabs.remove(at: index)
        logWidths[target.id] = nil
        if logDrag?.target === target { logDrag = nil }
        if model.activeLog === target {
            model.activeLog = model.logTabs.isEmpty ? nil : model.logTabs[min(index, model.logTabs.count - 1)]
        }
    }

    private func dragLog(_ target: KubernetesLogTab, travel: CGFloat) {
        guard let index = model.logTabs.firstIndex(where: { $0 === target }) else { return }
        let widths = model.logTabs.map { (logWidths[$0.id] ?? 0) + 4 }
        let shift = logDrag?.target === target ? logDrag?.shift ?? 0 : 0
        let slot = TabReorder.slot(from: index, offset: travel - shift, widths: widths)
        let offset = TabReorder.clamped(travel - shift, at: index, widths: widths)
        logDrag = (target, shift + slot.shift, offset - slot.shift)
        if slot.index != index {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                model.logTabs.remove(at: index)
                model.logTabs.insert(target, at: slot.index)
            }
        }
    }

    private func logPanel(client: KubernetesClient, context: KubernetesContext) -> some View {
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
                        let start = resizeStart ?? model.logHeight
                        resizeStart = start
                        model.logHeight = min(520, max(160, start - gesture.translation.height))
                    }
                    .onEnded { _ in resizeStart = nil })
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(model.logTabs) { target in
                            HStack(spacing: 6) {
                                Button { model.activeLog = target } label: {
                                    Label(target.title, systemImage: "doc.text")
                                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
                                }
                                .buttonStyle(.plain)
                                .padding(.leading, 10)
                                .frame(maxHeight: .infinity)
                                .overlay {
                                    TabInteraction(onSelect: { model.activeLog = target },
                                                   onMiddleClick: { closeLog(target) },
                                                   onDrag: { dragLog(target, travel: $0) },
                                                   onDragEnd: { logDrag = nil })
                                }
                                .help(target.pod.namespace + "/" + target.title)
                                Button { closeLog(target) } label: {
                                    Image(systemName: "xmark").font(.system(size: 10))
                                }
                                .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 17, height: 17), highlightsOnHover: true))
                                .accessibilityLabel("Close logs for " + target.title)
                            }
                            .padding(.trailing, 10).frame(height: 27)
                            .background(model.activeLog === target ? theme.selectedStrong.color : theme.elevated.color,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { logWidths[target.id] = $0 }
                            .offset(x: logDrag?.target === target ? logDrag?.offset ?? 0 : 0)
                            .zIndex(logDrag?.target === target ? 1 : 0)
                            .transaction { if logDrag?.target === target { $0.animation = nil } }
                            .id(target.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .background(TabStripScrolling())
                    .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true, includesHorizontal: true))
                }
                .frame(height: 52)
                .onChange(of: model.activeLog?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            if let activeLog = model.activeLog {
                KubernetesLogs(client: client, context: context.name, tab: activeLog, visible: visible)
                    .id(activeLog.id)
            }
        }
        .frame(height: model.logHeight)
        .background(theme.chrome.color)
    }

    private func details(_ resource: KubernetesResource, client: KubernetesClient,
                         context: KubernetesContext) -> some View {
        VStack(spacing: 0) {
            KubernetesActions(model: model, resource: resource, openShell: openShell, openLogs: openLogs) { name in
                openLogs(resource, name, previous: true)
            }
            if let rollout = model.rollout, rollout.id == resource.id {
                rolloutBar(rollout, showChildren: false)
            }
            HStack(spacing: 8) {
                if let owner = resource.owner {
                    Button {
                        model.openRelated(owner.kind, name: owner.name, namespace: resource.namespace, uid: owner.uid)
                    } label: {
                        Label(owner.kind.singularTitle + " · " + owner.name, systemImage: "square.stack.3d.up")
                            .lineLimit(1).truncationMode(.middle)
                    }.help(resource.controller)
                }
                if !resource.node.isEmpty {
                    Button { model.openRelated(.nodes, name: resource.node, namespace: nil) } label: {
                        Label("Node · " + resource.node, systemImage: "server.rack")
                            .lineLimit(1).truncationMode(.middle)
                    }.help("Open node " + resource.node)
                }
                if let target = resource.reference {
                    Button { openReference(target, from: resource) } label: {
                        Label(target.kind.singularTitle + " · " + target.name, systemImage: "link")
                            .lineLimit(1).truncationMode(.middle)
                    }.help("Open " + target.kind.singularTitle + " " + target.name)
                }
                if resource.kind == .deployments {
                    Button("ReplicaSets") { model.showChildren(of: resource, kind: .replicaSets) }
                }
                if resource.kind.isController {
                    controllerChildren(resource)
                }
                if resource.kind == .nodes {
                    Button("Pods on this node") { model.showPods(on: resource.name) }
                }
                Spacer()
                if resource.kind != .secrets {
                    Button { model.showManifest(resource, theme: theme) } label: {
                        Label(resource.kind == .events ? "View YAML" : "Edit YAML",
                              systemImage: resource.kind == .events ? "doc.text" : "pencil")
                    }
                }
            }
            .buttonStyle(SecondaryButtonStyle(theme: theme, height: 27, horizontalPadding: 8))
            .padding(.horizontal, 14).padding(.bottom, 10)
            if resource.kind == .nodes {
                HStack(spacing: 8) {
                    nodeActions(resource)
                    Spacer()
                }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 27, horizontalPadding: 8))
                .padding(.horizontal, 14).padding(.bottom, 10)
            }
            if !resource.workloadActions.isEmpty {
                HStack(spacing: 8) {
                    workloadActions(resource)
                    Spacer()
                }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 27, horizontalPadding: 8))
                .padding(.horizontal, 14).padding(.bottom, 10)
            }
            Divider1(theme.border)
            if resource.kind == .pods {
                PodDetailsView(client: client, context: context.name, pod: resource, revision: model.revision) { failure in
                    openLogs(resource, failure.id, previous: failure.previous)
                }
            } else {
                ResourceDetailsView(resource: resource, model: model, openLogs: openLogs)
            }
        }
        .id(resource.id)
        .frame(maxWidth: 480, maxHeight: .infinity, alignment: .top)
        .background(theme.chrome.color)
        .overlay(alignment: .leading) { Divider1(theme.borderStrong, vertical: true) }
        .shadow(color: .black.opacity(0.24), radius: 12, x: -5)

    }

    private func openReference(_ target: KubernetesResource.Owner, from resource: KubernetesResource) {
        model.openRelated(target.kind, name: target.name, namespace: target.kind.namespaced ? resource.namespace : nil)
    }

    @ViewBuilder
    private func nodeActions(_ node: KubernetesResource) -> some View {
        Button(node.unschedulable ? "Uncordon…" : "Cordon…") { model.maintenance = .cordon(node) }
            .disabled(!node.canManageNode || model.maintenanceRunning)
        Button("Drain…") { model.maintenance = .drain(node) }
            .disabled(!node.canManageNode || model.maintenanceRunning)
    }

    private func workloadActions(_ resource: KubernetesResource) -> some View {
        ForEach(resource.workloadActions, id: \.self) { action in
            Button(action.title + "…") {
                model.workloadChange = .init(resource: resource, action: action)
            }
            .disabled(model.updatingWorkload)
        }
    }

    private func controllerChildren(_ resource: KubernetesResource) -> some View {
        let kind: KubernetesKind = resource.kind == .cronJobs ? .jobs : .pods
        return Button(kind.title) { model.showChildren(of: resource, kind: kind) }
    }

    private func rolloutBar(_ resource: KubernetesResource, showChildren: Bool = true) -> some View {
        HStack(spacing: 10) {
            if model.updatingWorkload { ProgressView().controlSize(.small) }
            Text(resource.name).font(SBFont.ui(13, .semibold)).lineLimit(1)
            Text(model.rolloutMessage ?? resource.rollout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if showChildren {
                controllerChildren(resource)
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 26))
            }
            Button { model.dismissRollout() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(theme: theme, highlightsOnHover: true))
                .help("Dismiss rollout status")
                .disabled(model.updatingWorkload)
        }
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    private func toolbar(_ context: KubernetesContext) -> some View {
        let namespaces = model.namespaces
        let loadingNamespaces = model.loadingNamespaces
        let namespaceError = model.namespaceError
        return VStack(spacing: 10) {
            HStack {
                Text(context.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).help(context.server)
                Text(model.showsDashboard ? "Overview" : model.kind.title)
                    .foregroundStyle(theme.textSecondary.color).lineLimit(1)
                Spacer()
                if model.showsDashboard {
                    if let date = model.updatedAt {
                        Text(date, style: .time).foregroundStyle(theme.textSecondary.color)
                    }
                } else if model.kind.namespaced {
                    Menu {
                        Button("All namespaces") { model.selectNamespace(nil) }
                        ForEach(namespaces, id: \.self) { name in
                            Button(name) { model.selectNamespace(name) }
                        }
                        Divider()
                        if let namespaceError {
                            Text(namespaceError)
                        }
                        Button(loadingNamespaces ? "Loading namespaces…" : "Refresh namespaces") {
                            model.refreshNamespaces()
                        }
                        .disabled(loadingNamespaces)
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
                .buttonStyle(IconButtonStyle(theme: theme, highlightsOnHover: true))
                .help(model.autoRefresh ? "Stop auto-refresh" : "Enable auto-refresh")
                .accessibilityLabel("Auto-refresh every 30 seconds")
                .accessibilityValue(model.autoRefresh ? "On" : "Off")
                Button {
                    if model.kind.namespaced || model.showsDashboard { model.refreshNamespaces() }
                    model.reload()
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle(theme: theme, highlightsOnHover: true)).help("Refresh")
            }
            if !model.showsDashboard || !model.forwards.isEmpty {
                HStack {
                    if model.showsDashboard { Spacer() }
                    else {
                        if let workload = model.workload {
                            Button { model.selectKind(model.kind) } label: {
                                Label(workload.name, systemImage: "xmark").lineLimit(1)
                            }
                            .buttonStyle(SecondaryButtonStyle(theme: theme))
                            .help("Show all " + model.kind.title)
                        }
                        if model.unhealthyOnly {
                            Button { model.unhealthyOnly = false } label: {
                                Label("Unhealthy", systemImage: "xmark")
                            }.buttonStyle(SecondaryButtonStyle(theme: theme))
                        }
                        if let node = model.nodeFilter {
                            Button { model.nodeFilter = nil } label: {
                                Label(node, systemImage: "xmark")
                            }.buttonStyle(SecondaryButtonStyle(theme: theme))
                        }
                        SBTextField(text: $model.search, placeholder: "Search " + model.kind.title, font: .system(size: 13))
                    }
                    if !model.checkedResources.isEmpty {
                        Button("Copy names (\(model.checkedResources.count))") {
                            let names = model.resources.filter { model.checkedResources.contains($0.id) }
                                .map { "\($0.namespace)/\($0.name)" }
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
                        }.buttonStyle(SecondaryButtonStyle(theme: theme))
                    }
                    if !model.forwards.isEmpty {
                        Button("Ports (\(model.forwards.count))") { model.showForwards = true }
                            .buttonStyle(SecondaryButtonStyle(theme: theme))
                    }
                }
            }
        }.padding(14)
    }

    private struct ListQuery: Equatable, Sendable {
        let navigation: Int
        let revision: Int
        let search: String
        let unhealthyOnly: Bool
        let node: String?
        let sort: Column?
        let ascending: Bool

        func rows(from resources: [KubernetesResource]) -> [KubernetesResource] {
            let filtered = resources.filter { resource in
                if unhealthyOnly && !resource.isUnhealthy { return false }
                if let node, resource.node != node { return false }
                return search.isEmpty || resource.name.localizedCaseInsensitiveContains(search)
                    || resource.status.localizedCaseInsensitiveContains(search)
            }
            return sort?.sorted(filtered, ascending: ascending) ?? filtered
        }
    }

    @State private var listedRows: [KubernetesResource] = []
    @State private var listedNavigation: Int?

    private var listing: some View {
        let query = ListQuery(navigation: model.navigationRevision, revision: model.revision,
                              search: model.search, unhealthyOnly: model.unhealthyOnly,
                              node: model.nodeFilter, sort: sortColumn, ascending: ascending)
        let navigation = query.navigation
        let rows = listedNavigation == navigation ? listedRows : []
        return VStack(spacing: 0) {
            if model.loading && model.resources.isEmpty {
                ProgressView().controlSize(.small).padding(10)
            }
            if let error = model.error {
                Text(error).multilineTextAlignment(.center).padding(14)
            } else if rows.isEmpty && !model.loading && listedNavigation == navigation {
                Text("No matching resources").foregroundStyle(theme.textSecondary.color).padding(14)
            }
            if !rows.isEmpty {
                GeometryReader { geometry in
                    ScrollViewReader { proxy in
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(spacing: 0) {
                                tableRow(nil, visible: rows)
                                ForEach(rows) { resource in
                                    ResourceRow(resource: resource, selected: model.highlightedResourceID == resource.id,
                                                checked: model.checkedResources.contains(resource.id), widths: widths) {
                                        tableRow(resource, visible: rows)
                                    }
                                    .equatable()
                                        .id(resource.id)
                                }
                                if model.selected != nil {
                                    SwiftUI.Color.clear
                                        .frame(height: max(0, geometry.size.height - 40 - CGFloat(rows.count) * 35))
                                        .contentShape(Rectangle())
                                        .onTapGesture { model.selected = nil }
                                }
                            }
                            .frame(width: max(geometry.size.width, tableWidth))
                            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true, includesHorizontal: true))
                        }
                        .onChange(of: model.scrollTarget.flatMap { id in
                            rows.contains { $0.id == id } ? id : nil
                        }, initial: true) { _, target in
                            if let target { proxy.scrollTo(target, anchor: .topLeading) }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: query) {
            let resources = model.resources
            let result = await BlockingWork.wait { query.rows(from: resources) }
            guard !Task.isCancelled, navigation == model.navigationRevision else { return }
            listedRows = result
            listedNavigation = navigation
        }
        .background {
            if model.selected != nil {
                SwiftUI.Color.clear.contentShape(Rectangle()).onTapGesture { model.selected = nil }
            }
        }
    }

    private func tableRow(_ resource: KubernetesResource?, visible: [KubernetesResource]) -> some View {
        let selected = resource != nil && model.highlightedResourceID == resource?.id
        return HStack(spacing: 8) {
            checkbox(resource, visible: visible)
            if let resource {
                fields(resource).contentShape(Rectangle())
                    .onTapGesture { model.selected = resource }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { model.selected = resource }
            } else {
                fields(nil)
            }
            if let resource {
                ResourceMenuButton { resourceMenu(resource) }
                    .frame(width: 22, height: 24)
                .modifier(TitlebarHover(theme: theme, width: nil, height: nil))
                .fixedSize()
                .help(model.kind.singularTitle + " actions")
                .accessibilityLabel(model.kind.singularTitle + " actions")
            } else {
                SwiftUI.Color.clear.frame(width: 22)
            }
        }
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .overlay {
            if let resource {
                ResourceContextMenu { resourceMenu(resource) }
            }
        }
        .frame(height: resource == nil ? 40 : 35)
        .modifier(ResourceRowHighlight(selected: selected, kind: resource?.kind))
        .overlay(alignment: .bottom) { Divider1(theme.border) }
    }

    private func resourceMenu(_ resource: KubernetesResource) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Details") { model.selected = resource }
        if resource.kind != .secrets {
            menu.addAction(resource.kind == .events ? "View YAML" : "Edit YAML") {
                model.showManifest(resource, theme: theme)
            }
        }
        if let target = resource.reference {
            menu.addAction("Open " + target.kind.singularTitle) { openReference(target, from: resource) }
        }
        if resource.kind.isController {
            menu.addItem(.separator())
            let kind: KubernetesKind = resource.kind == .cronJobs ? .jobs : .pods
            menu.addAction(kind.title) { model.showChildren(of: resource, kind: kind) }
            if let owner = resource.owner {
                menu.addAction("Open " + owner.kind.singularTitle) {
                    model.openRelated(owner.kind, name: owner.name, namespace: resource.namespace, uid: owner.uid)
                }
            }
            if resource.kind == .deployments {
                menu.addAction("ReplicaSets") { model.showChildren(of: resource, kind: .replicaSets) }
            }
            for action in resource.workloadActions {
                menu.addAction(action.title + "…", enabled: !model.updatingWorkload) {
                    model.workloadChange = .init(resource: resource, action: action)
                }
            }
        }
        if resource.kind == .services {
            menu.addItem(.separator())
            menu.addAction("Forward Port…") { model.portPod = resource }
        }
        if resource.kind == .nodes {
            menu.addAction("Pods on this node") { model.showPods(on: resource.name) }
            let enabled = resource.canManageNode && !model.maintenanceRunning
            menu.addAction(resource.unschedulable ? "Uncordon…" : "Cordon…", enabled: enabled) {
                model.maintenance = .cordon(resource)
            }
            menu.addAction("Drain…", enabled: enabled) { model.maintenance = .drain(resource) }
        }
        if let target = resource.podTarget {
            menu.addAction("Open Pod") { model.openPod(target) }
        }
        if resource.kind == .pods {
            menu.addItem(.separator())
            menu.addContainers("Logs", names: resource.containers) { openLogs(resource, $0) }
            menu.addContainers("Shell", names: resource.containers) {
                openPodShell(model, resource, container: $0, openShell: openShell)
            }
            menu.addAction("Forward Port…") { model.portPod = resource }
            if let owner = resource.owner {
                menu.addAction("Open " + owner.kind.singularTitle) {
                    model.openRelated(owner.kind, name: owner.name, namespace: resource.namespace, uid: owner.uid)
                }
            }
            if !resource.node.isEmpty {
                menu.addAction("Open Node") { model.openRelated(.nodes, name: resource.node, namespace: nil) }
            }
            if let name = resource.previousContainers.first, resource.previousContainers.count == 1 {
                menu.addAction("Previous Logs · " + name) { openLogs(resource, name, previous: true) }
            } else if !resource.previousContainers.isEmpty {
                menu.addContainers("Previous Logs", names: resource.previousContainers) {
                    openLogs(resource, $0, previous: true)
                }
            }
            menu.addItem(.separator())
            menu.addAction("Delete Pod…", enabled: resource.canDeletePod && !model.deletingPod) {
                model.pendingPodDeletion = resource
            }
        }
        return menu
    }

    private func checkbox(_ resource: KubernetesResource?, visible: [KubernetesResource]) -> some View {
        let checked = resource.map { model.checkedResources.contains($0.id) }
            ?? visible.allSatisfy { model.checkedResources.contains($0.id) }
        return Button {
            let ids = resource.map { [$0.id] } ?? visible.map(\.id)
            if checked { model.checkedResources.subtract(ids) }
            else { model.checkedResources.formUnion(ids) }
        } label: {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? theme.text.color : theme.textSecondary.color)
                .frame(width: 22, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(resource.map { "Select " + $0.name } ?? "Select visible " + model.kind.title)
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
                if column == .name && (model.kind == .pods || model.kind == .nodes) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(resource?.warning == nil ? theme.textFaint.color : theme.textSecondary.color)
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
                Button { model.selectNamespace(resource.namespace) } label: {
                    Text(resource.namespace).underline().foregroundStyle(theme.ansiBlue.color)
                }
                .buttonStyle(.plain)
                .help("Filter by " + resource.namespace)
            case .cpu, .memory, .disk:
                if resource.kind == .nodes {
                    if let ratio = resource.nodeUsage[column] {
                        let value = ratio.formatted(.percent.precision(.fractionLength(1)))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(value).font(SBFont.ui(12))
                            GeometryReader { geometry in
                                Capsule().fill(theme.borderStrong.color)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(theme.accent.color)
                                            .frame(width: geometry.size.width * min(1, ratio))
                                    }
                            }.frame(height: 3)
                        }
                        .help([value, column == .cpu ? resource.cpu : column == .memory ? resource.memory : "Ephemeral storage"]
                            .joined(separator: " · "))
                    } else { text("—") }
                } else { text(column == .cpu ? resource.cpu : resource.memory) }
            case .taints: text(String(resource.taints.count)).help(resource.taints.joined(separator: "\n"))
            case .roles: text(resource.roles.joined(separator: ", "))
            case .containers: containers(resource)
            case .restarts: text(resource.restarts)
            case .controller:
                if let owner = resource.owner {
                    Button {
                        model.openRelated(owner.kind, name: owner.name, namespace: resource.namespace, uid: owner.uid)
                    } label: { text(resource.controller) }
                    .buttonStyle(.plain)
                } else { text(resource.controller) }
            case .node:
                if resource.node.isEmpty { text(resource.node) }
                else {
                    Button { model.openRelated(.nodes, name: resource.node, namespace: nil) } label: {
                        text(resource.node)
                    }.buttonStyle(.plain)
                }
            case .qos: text(resource.qos)
            case .status:
                let color = resourceColor(resource, theme: theme)
                HStack(spacing: 6) {
                    StatusDot(color: color)
                    Text(resource.status).foregroundStyle(color)
                }
                .help(resource.status)
            case .detail: text(resource.detail)
            case .address: text(resource.serviceAddress)
            case .ports: text(resource.servicePorts)
            case .age: text(resource.age)
            case .desired, .ready, .updated, .available, .succeeded, .failed, .active, .schedule, .lastRun:
                text(resource.controllerValue(column))
            }
        } else {
            Button {
                ascending = sortColumn != column || !ascending
                sortColumn = column
            } label: {
                HStack(spacing: 3) {
                    Text(column.heading(for: model.kind))
                    if sortColumn == column {
                        Image(systemName: ascending ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(theme.textSecondary.color)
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
                        .help(name + (ready.map { $0 ? " · Ready" : " · Not ready" } ?? ""))
                }
                if resource.containers.count > 6 { Text("+\(resource.containers.count - 6)") }
            }
            .help(resource.kind == .pods ? resource.ready + " ready" : resource.containers.joined(separator: ", "))
            .accessibilityLabel(resource.kind == .pods ? resource.ready + " containers ready" : resource.containers.joined(separator: ", "))
        }
    }

    private func text(_ value: String?) -> some View {
        let text = value.flatMap { $0.isEmpty ? nil : $0 } ?? "—"
        return Text(text).help(text)
    }

}

private struct ResourceRow<Content: View>: View, Equatable {
    let resource: KubernetesResource
    let selected: Bool
    let checked: Bool
    let widths: [KubernetesColumn: CGFloat]
    let content: () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.resource == rhs.resource && lhs.selected == rhs.selected &&
            lhs.checked == rhs.checked && lhs.widths == rhs.widths
    }

    var body: some View { content() }
}

private final class ResourceMenuItem: NSMenuItem {
    var handler: (() -> Void)?
    @objc func performAction() { handler?() }
}

private extension NSMenu {
    func addAction(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        let item = ResourceMenuItem(title: title, action: #selector(ResourceMenuItem.performAction), keyEquivalent: "")
        item.target = item
        item.handler = action
        item.isEnabled = enabled
        addItem(item)
    }

    func addContainers(_ title: String, names: [String], action: @escaping (String?) -> Void) {
        if names.count < 2 {
            addAction(title) { action(names.first) }
            return
        }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for name in names { submenu.addAction(name) { action(name) } }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}

private struct ResourceMenuButton: NSViewRepresentable {
    let menu: () -> NSMenu

    func makeNSView(context: Context) -> Button {
        let button = Button()
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        button.target = button
        button.action = #selector(Button.openMenu)
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.makeMenu = menu
    }

    final class Button: NSButton {
        var makeMenu: (() -> NSMenu)?
        @objc func openMenu() {
            makeMenu?().popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY : 0), in: self)
        }
    }
}

private struct ResourceContextMenu: NSViewRepresentable {
    let menu: () -> NSMenu

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ target: Target, context: Context) { target.makeMenu = menu }

    final class Target: NSView {
        var makeMenu: (() -> NSMenu)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    }
}

private struct ResourceRowHighlight: ViewModifier {
    @Environment(\.theme) private var theme
    @State private var hovered = false
    let selected: Bool
    let kind: KubernetesKind?

    func body(content: Content) -> some View {
        content
            .background(selected ? theme.selectedStrong.color : hovered ? theme.selected.color : .clear)
            .onHover { inside in
                guard kind != nil else { return }
                hovered = inside
                (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
            }
    }
}

private func resourceColor(_ pod: KubernetesResource, theme: Theme) -> SwiftUI.Color {
    if pod.kind.isController {
        switch pod.controllerHealth {
        case .healthy: return theme.accent.color
        case .warning: return theme.ansiYellow.color
        case .failed: return theme.ansiRed.color
        case .neutral: return theme.textSecondary.color
        }
    }
    switch pod.kind {
    case .nodes: return (pod.isUnhealthy ? theme.ansiRed : theme.accent).color
    case .events: return (pod.status == "Warning" ? theme.ansiYellow : theme.ansiBlue).color
    case .persistentVolumeClaims, .persistentVolumes:
        switch pod.status {
        case "Bound": return theme.accent.color
        case "Pending": return theme.ansiYellow.color
        case "Lost": return theme.ansiRed.color
        default: return theme.textSecondary.color
        }
    case .pods: break
    default: return theme.textSecondary.color
    }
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
    @State private var collapsedGroups: Set<String> = []

    var body: some View {
        if let client = model.client {
            navigation(client).font(.system(size: 13)).foregroundStyle(theme.text.color)
        }
        else if model.loading { ProgressView().controlSize(.small) }
    }

    private func navigation(_ client: KubernetesClient) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                sectionHeading("Clusters", symbol: "shippingbox")
                    .padding(.horizontal, 8)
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
                navRow("Overview", selected: model.showsDashboard) { model.showDashboard() }
                ForEach(KubernetesKind.groups, id: \.title) { group in
                    let collapsed = collapsedGroups.contains(group.title)
                    Button {
                        if collapsed { collapsedGroups.remove(group.title) }
                        else { collapsedGroups.insert(group.title) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 12)
                            sectionHeading(group.title, symbol: group.symbol)
                        }
                        .foregroundStyle(theme.textMuted.color)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(group.title)
                    .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
                    .onHover { inside in (inside ? NSCursor.pointingHand : NSCursor.arrow).set() }
                    .padding(.top, 8)
                    if !collapsed {
                        ForEach(group.kinds) { kind in
                            navRow(kind.title, selected: !model.showsDashboard && kind == model.kind) {
                                model.selectKind(kind)
                            }.padding(.leading, 30)
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
    }

    private func sectionHeading(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).frame(width: 14)
            Text(title.uppercased()).kerning(0.88)
        }
            .font(SBFont.ui(12, .semibold))
            .foregroundStyle(theme.textMuted.color)
            .padding(.bottom, 2)
    }

    @State private var hoveredRow: String?

    private func navRow(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(theme.text.color).lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
                .background(selected ? theme.selectedStrong.color : hoveredRow == name ? theme.selected.color : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .onHover { inside in
            (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
            if inside { hoveredRow = name }
            else if hoveredRow == name { hoveredRow = nil }
        }
    }

}

private struct KubernetesActions: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    let resource: KubernetesResource
    let openShell: (KubernetesCommand, String) -> Void
    let openLogs: (KubernetesResource, String?) -> Void
    let openPrevious: (String) -> Void
    @State private var container = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(resource.name).font(SBFont.ui(13, .semibold)).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle).help(resource.name)
                Spacer()
                Button { model.selected = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(theme: theme, highlightsOnHover: true))
                    .accessibilityLabel("Close details")
                    .help("Close details")
            }
            HStack(spacing: 6) {
                StatusDot(color: resourceColor(resource, theme: theme))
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
                    Button { model.portPod = resource } label: {
                        Label("Forward Port…", systemImage: "arrow.left.arrow.right")
                    }
                }
                if resource.kind == .pods {
                    Spacer()
                    Button(role: .destructive) { model.pendingPodDeletion = resource } label: {
                        Label("Delete…", systemImage: "trash").foregroundStyle(theme.ansiRed.color)
                    }
                    .disabled(!resource.canDeletePod || model.deletingPod)
                    .help("Delete Pod")
                }
            }
            .buttonStyle(SecondaryButtonStyle(theme: theme, horizontalPadding: 8))
            if resource.kind == .pods && resource.previousContainers.contains(container) {
                Button { openPrevious(container) } label: {
                    Label("Previous Logs · " + container, systemImage: "clock.arrow.circlepath")
                        .lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 27, horizontalPadding: 8))
            }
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
        let title = [context.name, resource.namespace + "/" + resource.name, container].compactMap { $0 }
        openShell(command, title.joined(separator: " · "))
    } catch { model.operationError = error.localizedDescription }
}

private struct KubernetesDialogSurface: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .foregroundStyle(theme.text.color)
            .background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.borderStrong.color))
            .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
    }
}

private struct MaintenanceConfirmation: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    let action: KubernetesBrowser.Maintenance
    let context: KubernetesContext
    @State private var plan: KubernetesDrainPlan?
    @State private var comparison: (current: String, target: String)?
    @State private var error: String?

    private var ready: Bool {
        guard error == nil, model.maintenanceError == nil, !model.maintenanceRunning else { return false }
        switch action {
        case .cordon: return true
        case .drain: return plan?.canDrain == true
        case .rollback: return comparison != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(action.title + " · " + action.resource.name).font(SBFont.ui(16, .semibold))
            Text([context.cluster, context.name, action.resource.namespace].filter { !$0.isEmpty }.joined(separator: " · "))
                .foregroundStyle(theme.textSecondary.color)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !model.maintenanceProgress.isEmpty {
                        group("Progress", Array(model.maintenanceProgress.reversed()))
                    }
                    if let message = error ?? model.maintenanceError {
                        Text(message).foregroundStyle(theme.ansiRed.color)
                    }
                    switch action {
                    case .cordon(let node):
                        Text(node.unschedulable ? "Allow new pods to be scheduled on this node."
                             : "Prevent new pods from being scheduled. Existing pods keep running.")
                    case .drain:
                        Text("Cordon the node and evict eligible pods. Disruption budgets can block eviction. The node stays cordoned.")
                        if let plan {
                            group("Evict", plan.evictions)
                            group("Keep", plan.skipped)
                            group("Blocked", plan.blockers)
                        } else if error == nil { ProgressView("Checking pods…") }
                    case .rollback(_, let revision):
                        Text("Restore the pod template from " + revision.name + ". Current replica count and rollout strategy are preserved.")
                        if let comparison {
                            HStack(alignment: .top, spacing: 12) {
                                template("Current", comparison.current)
                                template("Revision " + (revision.revision.map(String.init) ?? revision.name), comparison.target)
                            }
                        } else if error == nil { ProgressView("Comparing templates…") }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: compact ? 86 : 350)
            HStack {
                Spacer()
                Button(model.maintenanceError == nil ? "Cancel" : "Close") { model.dismissMaintenance() }
                    .keyboardShortcut(.cancelAction).disabled(model.maintenanceRunning)
                    .buttonStyle(SecondaryButtonStyle(theme: theme))
                Button(model.maintenanceRunning ? "Working…" : action.title) {
                    model.runMaintenance(action, plan: plan)
                }
                .disabled(!ready).opacity(ready ? 1 : 0.5)
                .buttonStyle(PrimaryButtonStyle(theme: theme))
            }
        }
        .padding(20).frame(width: compact ? 470 : 620)
        .modifier(KubernetesDialogSurface())
        .task {
            guard let client = model.client else { return }
            do {
                switch action {
                case .cordon: break
                case .drain(let node):
                    plan = try await client.drainPlan(node, context: context.name)
                case .rollback(let deployment, let revision):
                    comparison = try await client.rollbackComparison(deployment, context: context.name, to: revision)
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var compact: Bool {
        if case .cordon = action { return true }
        return false
    }

    private func group(_ title: String, _ rows: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !rows.isEmpty {
                Text(title + " · " + String(rows.count)).font(SBFont.ui(13, .semibold))
                ForEach(rows.indices, id: \.self) { index in
                    Text(verbatim: rows[index]).font(SBFont.ui(13))
                }
            }
        }
    }

    private func template(_ title: String, _ yaml: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(SBFont.ui(13, .semibold))
            Text(verbatim: yaml).font(SBFont.mono(12)).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WorkloadConfirmation: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    let change: KubernetesBrowser.WorkloadChange
    let context: KubernetesContext
    @State private var count = ""

    private var action: WorkloadAction? {
        if case .scale = change.action { return replicas.map(WorkloadAction.scale) }
        return change.action
    }

    private var explanation: String {
        switch change.action {
        case .restart:
            if change.resource.strategy == "OnDelete" {
                return "OnDelete updates the template. Existing pods keep running until they are deleted."
            }
            if let partition = change.resource.partition, partition > 0 {
                return "Only pods with ordinal \(partition) or higher will be replaced."
            }
            return "Kubernetes will replace pods using the controller’s update strategy."
        case .pause:
            switch change.resource.kind {
            case .jobs: return "Suspending this Job stops its active pods."
            case .cronJobs: return "Scheduled runs will pause. Existing Jobs keep running."
            default: return "Pause this Deployment’s rollout. Running pods remain available."
            }
        case .resume:
            return change.resource.kind == .cronJobs ? "Resume the schedule. Missed runs may start immediately." :
                "Resume this controller’s work."
        case .run: return "Create a Job now using the CronJob template."
        case .retry: return "Create a new Job from this Job’s template. The original run stays in history."
        case .scale: return ""
        }
    }

    private var replicas: Int? {
        guard let value = Int(count), (0...Int(Int32.max)).contains(value),
              value != change.resource.desiredReplicas else { return nil }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(change.action.title + " " + change.resource.kind.singularTitle)
                .font(SBFont.ui(16, .semibold))
            Text(context.cluster + " · " + context.name)
                .foregroundStyle(theme.textSecondary.color)
            Text(change.resource.namespace + "/" + change.resource.name)
                .font(SBFont.ui(14, .semibold))
            if case .scale = change.action {
                FormField(label: "Replicas") {
                    SBTextField(text: $count, placeholder: "0", font: SBFont.mono(13))
                }
                if let current = change.resource.desiredReplicas {
                    if let replicas {
                        Text("Replicas will change from \(current) to \(replicas).")
                        if replicas == 0 { Text("All pods managed by this controller will stop.").foregroundStyle(theme.ansiYellow.color) }
                    } else {
                        Text("Current replicas: \(current). Enter a different count from 0 to 2147483647.")
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            } else {
                Text(explanation)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.workloadChange = nil }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(SecondaryButtonStyle(theme: theme))
                Button(change.action.title) {
                    if let action { model.updateWorkload(change.resource, action: action) }
                }
                .disabled(action == nil)
                .buttonStyle(PrimaryButtonStyle(theme: theme))
                .opacity(action == nil ? 0.45 : 1)
            }
        }
        .padding(20).frame(width: 390)
        .modifier(KubernetesDialogSurface())
        .onAppear { count = change.resource.desiredReplicas.map(String.init) ?? "" }
    }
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

@MainActor
@Observable
final class KubernetesLogTab: Identifiable {
    let id = UUID()
    let pod: KubernetesResource
    let container: String?
    let previousOnly: Bool

    init(pod: KubernetesResource, container: String?, previousOnly: Bool) {
        self.pod = pod
        self.container = container
        self.previousOnly = previousOnly
    }

    var title: String {
        [pod.name, container, previousOnly ? "Previous" : nil].compactMap { $0 }.joined(separator: " / ")
    }

    var text = ""
    var showPrevious = false
    var previous: Bool { previousOnly || showPrevious }
    var paused = false
    var live: Bool { !previous && !paused }
    var search = ""
    var revision = 0
    var loadedRevision: Int?
    var message: String?
    var failed = false
    var finished = false
}

private struct KubernetesLogs: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    @Bindable var tab: KubernetesLogTab
    let visible: Bool

    @State private var filteredText = ""
    @State private var filterTask: Task<Void, Never>?

    private func filterLogs() {
        guard visible, !tab.search.isEmpty, filterTask == nil else { return }
        let query = tab.search
        filterTask = Task {
            // Coalesce incoming chunks while the previous snapshot is being searched.
            while !Task.isCancelled {
                let snapshot = tab.text
                let result = await BlockingWork.wait {
                    snapshot.components(separatedBy: "\n").filter {
                        $0.localizedCaseInsensitiveContains(query)
                    }.joined(separator: "\n")
                }
                guard !Task.isCancelled else { return }
                filteredText = result
                if snapshot == tab.text { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !Task.isCancelled { filterTask = nil }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SBTextField(text: $tab.search, placeholder: "Filter log lines", font: .system(size: 13))
                Spacer()
                if tab.previousOnly {
                    Text("Previous run").foregroundStyle(theme.textSecondary.color)
                } else {
                    Toggle("Previous container", isOn: $tab.showPrevious)
                        .help("Show logs from the previous run of this container in the same pod.")
                        .onChange(of: tab.previous) {
                            tab.paused = false
                            tab.loadedRevision = nil
                            tab.text = ""
                        }
                }
                if tab.failed {
                    Button("Retry") { tab.revision += 1 }
                } else if tab.previous || tab.finished {
                    Button("Refresh") { tab.revision += 1 }
                } else {
                    Button(tab.paused ? "Resume" : "Pause") { tab.paused.toggle() }
                }
            }
            if let message = tab.message {
                Text(message).foregroundStyle(theme.textSecondary.color)
            }
            LogTerminal(text: tab.search.isEmpty ? tab.text : filteredText, theme: theme)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .foregroundStyle(theme.text.color)
        .onChange(of: tab.search, initial: true) {
            filterTask?.cancel()
            filterTask = nil
            filteredText = ""
            filterLogs()
        }
        .onChange(of: tab.text) { filterLogs() }
        .onChange(of: visible) {
            if visible {
                filterLogs()
            } else {
                filterTask?.cancel()
                filterTask = nil
            }
        }
        .onDisappear {
            filterTask?.cancel()
            filterTask = nil
        }
        .task(id: "\(tab.revision)-\(tab.previous)-\(tab.live)-\(visible)") {
            guard visible else { return }
            if tab.loadedRevision == tab.revision { return }
            tab.failed = false
            tab.finished = false
            if tab.paused { tab.message = "Paused"; return }
            tab.message = "Loading…"
            do {
                if tab.live {
                    while !Task.isCancelled {
                        let stream = try await client.followLogs(pod: tab.pod, context: context, container: tab.container)
                        guard !Task.isCancelled else { return }
                        tab.message = "Waiting for log output…"
                        var firstChunk = true
                        for try await chunk in stream {
                            guard !Task.isCancelled else { return }
                            tab.message = nil
                            if firstChunk { tab.text = ""; firstChunk = false }
                            tab.text += chunk
                            if tab.text.utf8.count > 1_048_576 {
                                tab.text = String(decoding: tab.text.utf8.suffix(786_432), as: UTF8.self)
                            }
                        }
                        try Task.checkCancellation()
                        let finished = try await client.verifyLogTarget(tab.pod, context: context, container: tab.container)
                        guard !Task.isCancelled else { return }
                        if finished {
                            tab.finished = true
                            tab.loadedRevision = tab.revision
                            if firstChunk { tab.text = "" }
                            tab.message = tab.text.isEmpty ? "Container finished · No logs" : "Container finished"
                            return
                        }
                        tab.message = "Reconnecting…"
                        try await Task.sleep(for: .seconds(2))
                    }
                } else {
                    let logs = try await client.logs(pod: tab.pod, context: context, container: tab.container, previous: tab.previous)
                    guard !Task.isCancelled else { return }
                    tab.text = logs
                    tab.loadedRevision = tab.revision
                    tab.message = logs.isEmpty ? "No logs" : nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? KubernetesError == .replacedPod { tab.text = "" }
                tab.failed = true
                if error as? KubernetesError == .containerWaiting, tab.pod.status == "ImagePullBackOff" {
                    tab.message = "ImagePullBackOff · Kubernetes could not pull the image. See pod events."
                } else {
                    tab.message = error.localizedDescription
                }
            }
        }
    }
}

private extension KubernetesColumn {
    func heading(for kind: KubernetesKind) -> String {
        switch (self, kind) {
        case (.desired, .jobs): "Completions"
        case (.detail, .nodes): "Version"
        case (.status, .nodes): "Conditions"
        case (.detail, .ingresses): "Hosts"
        case (.detail, .events): "Event"
        case (.detail, .persistentVolumeClaims): "Capacity / Storage class"
        case (.detail, .configMaps): "Options"
        case (.detail, .secrets): "Keys"
        case (.status, .services), (.status, .events), (.status, .secrets): "Type"
        case (.status, .ingresses): "Class"
        case (.status, .configMaps): "Keys"
        default: rawValue
        }
    }


    var initialWidth: CGFloat {
        switch self {
        case .name: 160
        case .namespace, .node: 125
        case .disk, .taints: 68
        case .roles: 100
        case .cpu: 64
        case .memory: 82
        case .containers: 82
        case .restarts: 68
        case .controller: 128
        case .qos: 80
        case .status: 130
        case .age: 54
        case .desired: 102
        case .ready, .failed, .active: 62
        case .updated, .available, .succeeded: 82
        case .schedule: 146
        case .lastRun: 94
        case .detail: 250
        case .address: 160
        case .ports: 130
        }
    }
}


private struct LogTerminal: NSViewRepresentable {
    let text: String
    let theme: Theme

    @MainActor final class Coordinator {
        let terminal = SwiftTerm.TerminalView(frame: .zero, font: SBFont.nsMono(13))
        var rendered = ""
        var themeID: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TerminalPane.Container {
        let container = TerminalPane.Container()
        container.mount(context.coordinator.terminal)
        return container
    }

    func updateNSView(_ container: TerminalPane.Container, context: Context) {
        let state = context.coordinator
        let view = state.terminal
        if state.themeID != theme.id {
            TerminalStyle.applyPalette(theme: theme, font: SBFont.nsMono(13), to: view)
            state.themeID = theme.id
        }
        guard text != state.rendered else { return }
        if !text.hasPrefix(state.rendered) {
            view.feed(text: "\u{1b}[3J\u{1b}[2J\u{1b}[H")
            state.rendered = ""
        }
        // Pod output is untrusted. Only the viewer may send terminal commands.
        let suffix = text.utf8.dropFirst(state.rendered.utf8.count)
        let output = String(decoding: suffix, as: UTF8.self).unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || ($0.value >= 32 && !(127...159).contains($0.value))
        }
        view.feed(text: String(output).replacingOccurrences(of: "\n", with: "\r\n"))
        state.rendered = text
    }
}

extension KubernetesBrowser {
    func showManifest(_ resource: KubernetesResource, theme: Theme) {
        guard let client, let context else { return }
        if let manifestWindow, manifestWindow.resourceID == resource.id, manifestWindow.context == context.name {
            manifestWindow.showWindow(nil)
            return
        }
        let previous = manifestWindow?.window?.frame
        if let manifestWindow, !manifestWindow.canClose() { return }
        manifestWindow?.close()
        let controller = ManifestWindow(resource: resource, client: client, context: context.name, theme: theme)
        controller.onClose = { [weak self] in self?.manifestWindow = nil }
        controller.onApply = { [weak self] _ in
            guard let self, self.context == context, self.kind == resource.kind else { return }
            self.reload()
        }
        manifestWindow = controller
        if let previous { controller.window?.setFrame(previous, display: false) }
        controller.showWindow(nil)
    }
}

final class ManifestWindow: NSWindowController, NSWindowDelegate {
    let resourceID: String
    let context: String
    var onClose: (() -> Void)?
    var onApply: ((KubernetesResource.Manifest) -> Void)?
    private let draft: ManifestDraft
    var hasPendingChanges: Bool { draft.dirty || draft.saving }

    func canClose() -> Bool {
        guard !draft.saving else { return false }
        guard draft.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard YAML changes?"
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canClose() }

    init(resource: KubernetesResource, client: KubernetesClient, context: String, theme: Theme) {
        resourceID = resource.id
        self.context = context
        draft = ManifestDraft()
        let window = FormWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let title = resource.kind == .events ? "View YAML" : "Edit YAML"
        window.title = "\(resource.name) — \(title)"
        window.appearance = theme.appearance
        window.backgroundColor = theme.chrome.nsColor
        window.onCancel = { [weak self] in self?.window?.performClose(nil) }
        let view = ManifestView(client: client, context: context, resource: resource, draft: draft) { [weak self] document in
            self?.onApply?(document)
        }
            .environment(\.theme, theme)
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        window.contentViewController = host
        window.contentMinSize = NSSize(width: 380, height: 240)
        window.setContentSize(NSSize(width: 760, height: 620))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        onClose?()
    }
}

@MainActor
@Observable
private final class ManifestDraft {
    var document: KubernetesResource.Manifest?
    var text = ""
    var editing: Bool { document?.editable != nil }
    var saving = false
    var dirty: Bool { editing && document?.editable != text }
}

private struct ManifestView: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    let resource: KubernetesResource
    @Bindable var draft: ManifestDraft
    let onApply: (KubernetesResource.Manifest) -> Void
    @State private var error: String?
    @State private var applied = false
    private var yaml: String { draft.text }
    @State private var query = ""
    @State private var match = 0

    private var matches: [NSRange] {
        guard !query.isEmpty else { return [] }
        let source = yaml as NSString
        var results: [NSRange] = []
        var start = 0
        while start < source.length {
            let range = source.range(of: query, options: [.caseInsensitive, .literal],
                                     range: NSRange(location: start, length: source.length - start))
            guard range.location != NSNotFound else { break }
            results.append(range)
            start = NSMaxRange(range)
        }
        return results
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(resource.kind.singularTitle + " · " + context).font(SBFont.ui(14, .semibold))
                    .lineLimit(1)
                Spacer()
                if draft.editing {
                    Button("Revert") { displayDocument() }.disabled(!draft.dirty || draft.saving)
                    Button(draft.saving ? "Applying…" : "Apply") { apply() }
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!draft.dirty || draft.saving)
                }
                Button("Copy YAML") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(yaml, forType: .string)
                }.disabled(yaml.isEmpty)
            }
            if let error {
                Text(error).foregroundStyle(theme.ansiRed.color).frame(maxWidth: .infinity, alignment: .leading)
            } else if applied {
                Text("Changes applied").foregroundStyle(theme.accent.color)
            }
            if draft.editing {
                Text("Live resource · Sensitive values are visible. Apply updates this resource in " + context + ".")
                    .foregroundStyle(theme.textSecondary.color).font(SBFont.ui(12))
            }
            if draft.document == nil {
                if error == nil { ProgressView().frame(maxHeight: .infinity) }
            } else {
                let hits = matches
                HStack {
                    SBTextField(text: $query, placeholder: "Find in YAML", font: SBFont.ui(13))
                        .onChange(of: query) { match = 0 }
                        .onChange(of: yaml) { match = 0 }
                    if !query.isEmpty {
                        Text(hits.isEmpty ? "0" : "\(match + 1) / \(hits.count)").monospacedDigit()
                        Button { match = (match + hits.count - 1) % hits.count } label: {
                            Image(systemName: "chevron.up")
                        }.buttonStyle(IconButtonStyle(theme: theme, highlightsOnHover: true))
                            .disabled(hits.isEmpty).help("Previous match")
                        Button { match = (match + 1) % hits.count } label: {
                            Image(systemName: "chevron.down")
                        }.buttonStyle(IconButtonStyle(theme: theme, highlightsOnHover: true))
                            .disabled(hits.isEmpty).help("Next match")
                    }
                }
                ManifestText(yaml: $draft.text, editable: draft.editing && !draft.saving,
                             selection: hits.indices.contains(match) ? hits[match] : nil, theme: theme)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(theme.text.color)
        .background(theme.chrome.color)
        .task(id: resource.id) {
            do {
                let document = try await client.manifest(resource, context: context)
                guard !Task.isCancelled, draft.document == nil else { return }
                draft.document = document
                displayDocument()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
    private func displayDocument() {
        draft.text = draft.document?.editable ?? draft.document?.preview ?? ""
        error = nil
        applied = false
        match = 0
    }

    private func apply() {
        guard let version = draft.document?.version, draft.dirty, !draft.saving else { return }
        draft.saving = true
        error = nil
        Task {
            defer { draft.saving = false }
            do {
                let document = try await client.applyManifest(resource, context: context, yaml: yaml, version: version)
                draft.document = document
                displayDocument()
                applied = true
                onApply(document)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ManifestText: NSViewRepresentable {
    @Binding var yaml: String
    let editable: Bool
    let selection: NSRange?
    let theme: Theme

    final class Coordinator: NSObject, NSTextViewDelegate {
        var selection: NSRange?
        var themeID: String?
        var rendered = ""
        var yaml: Binding<String>

        init(yaml: Binding<String>) { self.yaml = yaml }

        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            yaml.wrappedValue = text.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(yaml: $yaml) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let text = scroll.documentView as? NSTextView else { return scroll }
        text.delegate = context.coordinator
        text.isEditable = editable
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.string = yaml
        text.font = SBFont.nsMono(12)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        let coordinator = context.coordinator
        coordinator.yaml = $yaml
        text.isEditable = editable
        if text.string != yaml {
            text.string = yaml
            text.undoManager?.removeAllActions()
            coordinator.selection = nil
        }
        if coordinator.themeID != theme.id || coordinator.rendered != yaml {
            coordinator.themeID = theme.id
            coordinator.rendered = yaml
            text.backgroundColor = theme.terminal.nsColor
            text.insertionPointColor = theme.ansiText.nsColor
            highlight(text)
        }
        guard context.coordinator.selection != selection else { return }
        context.coordinator.selection = selection
        text.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: text.string.utf16.count))
        if let selection {
            text.layoutManager?.addTemporaryAttribute(.backgroundColor, value: theme.findMatch.nsColor, forCharacterRange: selection)
            text.scrollRangeToVisible(selection)
        }
    }

    // The manifest serializer emits one mapping entry or sequence item per line.
    // Quoted keys and values use JSON escapes, including embedded colons.
    private static let tokens = try? NSRegularExpression(
        pattern: #"(?m)^ *(?:("(?:\\.|[^"\\])*"|[^:\n]+):|-)(?: (.+))?$"#
    )

    private func highlight(_ text: NSTextView) {
        guard let storage = text.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.addAttribute(.foregroundColor, value: theme.ansiText.nsColor, range: full)
        Self.tokens?.enumerateMatches(in: yaml, range: full) { match, _, _ in
            guard let match else { return }
            let key = match.range(at: 1)
            if key.location != NSNotFound {
                storage.addAttribute(.foregroundColor, value: theme.ansiBlue.nsColor, range: key)
            }
            let scalar = match.range(at: 2)
            guard scalar.location != NSNotFound else { return }
            let value = (yaml as NSString).substring(with: scalar)
            let color: NSColor
            switch value {
            case #""<redacted>""#: color = theme.ansiDim.nsColor
            case "true", "false", "null": color = theme.ansiYellow.nsColor
            default: color = Double(value) == nil ? theme.ansiGreen.nsColor : theme.ansiYellow.nsColor
            }
            storage.addAttribute(.foregroundColor, value: color, range: scalar)
        }
    }
}
