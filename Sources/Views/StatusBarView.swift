import SwiftUI

struct StatusBarView: View {
    @Environment(\.theme) private var theme
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStorage.self) private var storage
    @Environment(SnippetStore.self) private var snippetStore
    @Environment(ThemeStore.self) private var themeStore

    var body: some View {
        HStack(spacing: 14) {
            if let tab = connectionStore.active {
                // One walk for all three lookups below.
                let index = sessionStore.sessionIndex
                let colorID = tab.sessionID.flatMap { index.colorID[$0] }
                let groupColor = GroupColor.rgb(for: colorID)
                let groupTextColor = GroupColor.rgb(for: colorID, on: theme)

                HStack(spacing: 6) {
                    if let browser = tab.kubernetes, browser.error != nil {
                        StatusDot(color: theme.ansiRed.color)
                        Text("Request failed")
                    } else if let browser = tab.kubernetes, browser.client == nil && browser.loading {
                        StatusDot(color: theme.textFaint.color)
                        Text("Loading")
                    } else {
                        StatusDot(color: tab.state.isRunning ? theme.accent.color : theme.ansiRed.color)
                        Text(stateLabel(tab.state))
                    }
                }

                Text(tab.kubernetes?.location ?? "\(tab.address) · \(tab.keyDescription)")
                    .font(SBFont.mono(11.5))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if tab.isLoggedIn && tab.agentForwardingRequested {
                    AgentKeysButton(title: "Agent", requested: true)
                        .id(tab.id)
                        .layoutPriority(2)
                }

                if let path = tab.sessionID.flatMap({ index.path[$0] }), !path.isEmpty {
                    Text(path)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(groupColor?.tileFill ?? theme.elevated.color)
                        )
                        .foregroundStyle((groupTextColor ?? theme.textSecondary).color)
                }

                Spacer(minLength: 0)

                unsavedNote

                if connectionStore.isBroadcasting && connectionStore.canBroadcast {
                    let panes = (0..<connectionStore.layout.paneCount)
                        .filter { connectionStore.receivesBroadcast(pane: $0) }.count
                    Label("Input to \(panes) panes", systemImage: "antenna.radiowaves.left.and.right")
                        .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
                        .foregroundStyle(theme.ansiYellow.color)
                        .fixedSize()
                        .layoutPriority(2)
                }

                if let log = tab.log {
                    Label("Log", systemImage: "record.circle")
                        .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
                        .foregroundStyle(theme.ansiRed.color)
                        .help("Writing this tab's output to \(log.url.lastPathComponent)")
                        .fixedSize()
                        .layoutPriority(2)
                }

                TunnelStatusItem()
                RDPTransferStatusItem()
                VNCTransferStatusItem()

                if themeStore.showServerLoad {
                    ActiveServerLoadItem(tab: tab)
                        .id(tab.id)
                }

                // Only the size: "UTF-8 · xterm-256color" was the same on
                // every tab, always, so it told nobody anything. A remote
                // desktop's is in pixels; its terminal's means nothing there.
                // It has no server load: that is read over ssh, and an RDP
                // tab has no ssh to its server.
                if let desktop = tab.desktop {
                    if let size = desktop.size {
                        // Verbatim: a localized Text groups the digits, "2 432".
                        Text(verbatim: "\(Int(size.width))×\(Int(size.height))")
                            .font(SBFont.mono(11.5))
                            .help("Remote desktop size in pixels")
                        if desktop.zoom != 100 {
                            Text(verbatim: "\(desktop.zoom)%")
                                .font(SBFont.mono(11.5))
                                .help("Zoom: ⌘+ and ⌘− change it, ⌘0 goes back to the session's")
                        }
                    }
                } else if let size = tab.vnc?.size {
                    Text(verbatim: "\(Int(size.width))×\(Int(size.height))")
                        .font(SBFont.mono(11.5))
                        .help("VNC desktop size in pixels; scaled to fit the tab")
                } else if tab.kind.hasTerminal, tab.columns > 0 {
                    Text("\(tab.columns)×\(tab.rows)")
                        .font(SBFont.mono(11.5))
                        .help("Terminal size: columns × rows")
                }
            } else {
                Text("No active connections")
                Spacer(minLength: 0)
                unsavedNote
                // Tunnel-only connections have no tab, so they show here too.
                TunnelStatusItem()
            }
        }
        .font(SBFont.ui(11.5))
        .foregroundStyle(theme.textMuted.color)
        .padding(.horizontal, 14)
    }

    /// A launch route or `-sb-sample` keeps the tree in memory. Without a sign
    /// of it, sessions created in such a window look saved and are not — which
    /// is how a debug launch once passed for the real app.
    @ViewBuilder
    private var unsavedNote: some View {
        if storage.hasUnsavedChanges || snippetStore.hasUnsavedChanges {
            Button {
                storage.retrySave()
                snippetStore.retrySave()
            } label: {
                Label("Unsaved changes · Retry", systemImage: "exclamationmark.triangle")
                    .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.ansiRed.color)
            .help("The changes are still in memory. Click to try saving again before quitting.")
            .fixedSize()
            .layoutPriority(3)
        } else if storage.url == nil {
            Text("In memory only — not saved")
                .foregroundStyle(theme.ansiYellow.color)
                .accessibilityLabel("Sessions in this window are not saved")
        }
    }

    /// "Connected" means the ssh process is alive — see `Connection.State`.
    private func stateLabel(_ state: Connection.State) -> String {
        switch state {
        case .running: "Connected"
        case .exited: "Disconnected"
        case .failed: "Could not connect"
        }
    }
}

/// Keep periodic metric updates out of the parent status bar's body.
struct AgentKeysButton: View {
    @Environment(\.theme) private var theme
    let title: String
    let requested: Bool
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button { showing.toggle() } label: {
            Label(title, systemImage: "key")
                .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 11))
                .font(SBFont.ui(12, .medium))
                .foregroundStyle((requested ? theme.accent : theme.textSecondary).color)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(hovering || showing ? theme.selected.color : theme.elevated.color))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(requested ? "Agent forwarding requested. View local keys." : "View local SSH agent keys.")
        .popover(isPresented: $showing) {
            AgentKeysPopover(requested: requested)
                .environment(\.theme, theme)
        }
    }
}

private struct AgentKeysPopover: View {
    @Environment(\.theme) private var theme
    let requested: Bool
    @State private var keys: AgentKeys?
    @State private var listHeight: CGFloat = 250

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Default local SSH agent")
                .font(SBFont.ui(14, .semibold))
            Text("SSH config can select a different agent for this host.")
                .foregroundStyle(theme.textSecondary.color)
            if requested {
                Text("Forwarding requested. The server may deny access.")
                    .foregroundStyle(theme.textSecondary.color)
            }
            Divider1(theme.border)
            switch keys {
            case nil:
                ProgressView().controlSize(.small)
            case .unavailable:
                Text("The local SSH agent is unavailable.")
            case .empty:
                Text("No keys are loaded in the local agent.")
            case .keys(let lines):
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(lines.indices, id: \.self) { index in
                            Text(verbatim: lines[index])
                                .font(SBFont.mono(11.5))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                        listHeight = min(250, $0)
                    }
                }
                .frame(height: listHeight)
            }
        }
        .font(SBFont.ui(12))
        .foregroundStyle(theme.text.color)
        .padding(16)
        .frame(width: 440, alignment: .leading)
        .task { keys = await AgentKeys.load() }
    }
}

private struct ActiveServerLoadItem: View {
    @Environment(\.theme) private var theme
    let tab: Connection

    var body: some View {
        if let load = tab.serverLoad {
            // Offered room before the address, which truncates.
            ServerLoadView(tab: tab, load: load, theme: theme)
                .id(tab.id)
                .layoutPriority(1)
        }
    }
}

struct VNCTransferStatusItem: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    var body: some View {
        if let desktop = connectionStore.connections.compactMap(\.vnc).first(where: { $0.fileCopy != nil }),
           let copy = desktop.fileCopy {
            HStack(spacing: 6) {
                Label(label(copy), systemImage: copy.error != nil ? "exclamationmark.triangle" :
                      copy.done ? "checkmark" : copy.sending ? "arrow.up.doc" : "arrow.down.doc")
                    .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
                    .foregroundStyle(copy.error != nil ? theme.ansiRed.color : theme.accent.color)
                    .help(copy.error ?? (copy.sending ? "Copying files to the remote desktop" : "Copying files to the Mac's clipboard"))
                Button { desktop.dismissFileCopy() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help(copy.done || copy.error != nil ? "Dismiss" : "Stop copying")
            }
            .fixedSize().layoutPriority(2)
        }
    }
    private func label(_ copy: VNCDesktop.FileCopy) -> String {
        if copy.error != nil { return "Copying files failed" }
        if copy.done {
            if !copy.sending { return "Files ready to paste" }
            switch copy.paste {
            case .ready: return "Files ready to paste"
            case .waiting: return "Files uploaded · sending Paste…"
            case .sent: return "Files uploaded · Paste sent"
            case .cancelled, nil: return "Files uploaded · Paste cancelled"
            }
        }
        let bytes = ByteCountFormatter.string(fromByteCount: copy.copied, countStyle: .file)
        return "Copying files… \(bytes)"
    }
}

/// A short grace period lets the pointer cross the gap to the popover.
struct LoadPopoverState {
    enum Metric { case system, disk, network }
    var active: Metric?
    var hovered: Metric?
    var insideDetails = false
    var openedByClick = false

    mutating func click(_ metric: Metric) {
        self = active == metric ? LoadPopoverState() : LoadPopoverState(active: metric, openedByClick: true)
    }

    mutating func hover(_ metric: Metric, entering: Bool) {
        if entering {
            hovered = metric
        } else if hovered == metric {
            hovered = nil
        }
    }

    enum Pending: Equatable { case show(Metric), hide }
    var pending: Pending? {
        guard !openedByClick, !insideDetails, hovered != active else { return nil }
        return hovered.map(Pending.show) ?? .hide
    }

    mutating func apply(_ action: Pending) {
        guard pending == action else { return }
        active = hovered
    }
}

/// The server in front: CPU, memory, mounted file systems and traffic.
private struct ServerLoadView: View {
    var tab: Connection
    var load: ServerLoad
    var theme: Theme

    @Environment(ThemeStore.self) private var themeStore
    @State private var details = LoadPopoverState()

    var body: some View {
        HStack(spacing: 0) {
            detailsButton
            if !load.fileSystems.isEmpty {
                metricDivider
                diskButton
            }
            metricDivider
            networkButton
        }
        .font(SBFont.ui(11.5).monospacedDigit())
        .accessibilityElement(children: .contain)
        .onChange(of: themeStore.showLoadOnHover) { details = LoadPopoverState() }
        .task(id: details.pending) {
            guard let action = details.pending else { return }
            try? await Task.sleep(for: .milliseconds(action == .hide ? 300 : 250))
            guard !Task.isCancelled, NSApp.isActive else { return }
            details.apply(action)
        }
    }

    private var detailsButton: some View {
        metricButton(.system, help: "Show server load history") {
            HStack(spacing: 0) {
                figure("CPU", title: "CPU", icon: "cpu", value: load.cpu.map(ServerLoad.percent) ?? "–",
                       valueWidth: 32, warns: (load.cpu ?? 0) >= 0.9)
                metricDivider
                figure("Memory", title: "RAM", icon: "memorychip",
                       value: "\(ServerLoad.gigabytes(load.memoryUsed))/\(ServerLoad.gigabytes(load.memoryTotal)) GB",
                       valueWidth: 62, warns: load.memoryShare >= 0.9)
            }
            .fixedSize()
            .contentShape(Rectangle())
        } details: {
            ServerLoadDetails(tab: tab, theme: theme, section: .system)
        }
        .accessibilityLabel("Server load details")
    }

    private var diskButton: some View {
        let root = load.fileSystems.first { $0.path == "/" }
        let fullMounts = load.fileSystems.filter(\.isNearlyFull)
        let help = fullMounts.isEmpty ? "Show disk details"
            : "Disk space low on " + fullMounts.map(\.path).joined(separator: ", ")
        return metricButton(.disk, help: help) {
            HStack(spacing: 3) {
                metricIcon("internaldrive")
                    .accessibilityHidden(true)
                figure("Root file system", title: "Disk /", value: root.map { "\($0.percent)%" } ?? "–",
                       valueWidth: 32, warns: load.fileSystems.contains(where: \.isNearlyFull))
            }
            .fixedSize()
        } details: {
            DiskDetails(mounts: load.fileSystems, theme: theme)
        }
        .accessibilityLabel("Disk details")
        .accessibilityValue(load.fileSystems.map { "\($0.path) \($0.percent)%" }.joined(separator: ", "))
    }

    private var networkButton: some View {
        metricButton(.network, help: "Show network details") {
            ViewThatFits(in: .horizontal) {
                networkLabel(showsRates: true).fixedSize()
                networkLabel(showsRates: false).fixedSize()
            }
        } details: {
            ServerLoadDetails(tab: tab, theme: theme, section: .network)
        }
        .accessibilityLabel("Network details")
    }

    private func networkLabel(showsRates: Bool) -> some View {
        HStack(spacing: 0) {
            if showsRates {
                figure("Network receive", icon: "arrow.down", value: ServerLoad.rate(load.receiveRate),
                       valueWidth: 53)
                metricDivider
                figure("Network send", icon: "arrow.up", value: ServerLoad.rate(load.sendRate),
                       valueWidth: 53)
            } else {
                metricIcon("arrow.up.arrow.down")
                    .frame(width: 20, height: 15)
            }
        }
        .contentShape(Rectangle())
    }

    private func metricButton<Label: View, Content: View>(
        _ metric: LoadPopoverState.Metric, help: String,
        @ViewBuilder label: () -> Label, @ViewBuilder details content: @escaping () -> Content
    ) -> some View {
        let presented = Binding(get: { details.active == metric }, set: { shown in
            if !shown && details.active == metric { details = LoadPopoverState() }
        })
        return Button { details.click(metric) } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(themeStore.showLoadOnHover ? "" : help)
        .onHover { entering in
            if themeStore.showLoadOnHover { details.hover(metric, entering: entering) }
        }
        .popover(isPresented: presented, arrowEdge: .top) {
            content()
                .contentShape(Rectangle())
                .onHover { inside in
                    if details.active == metric { details.insideDetails = inside }
                }
        }
    }

    private var metricDivider: some View {
        Rectangle()
            .fill(theme.borderStrong.color)
            .frame(width: 1, height: 11)
            .padding(.leading, 2)
            .padding(.trailing, 5)
            .accessibilityHidden(true)
    }

    private func metricIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 10, weight: .medium))
            .frame(width: 11)
    }

    /// Past 90% the figure turns yellow: something worth a look.
    private func figure(_ label: String, title: String? = nil, icon: String? = nil, value: String,
                        valueWidth: CGFloat, warns: Bool = false) -> some View {
        HStack(spacing: 3) {
            if let icon {
                metricIcon(icon)
            }
            if let title {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(value)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle((warns ? theme.ansiYellow : theme.textSecondary).color)
                .frame(width: valueWidth, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

private struct DiskDetails: View {
    let mounts: [MountedFileSystem]
    let theme: Theme

    var body: some View {
        let rows = mounts.map { mount in
            (mount: mount, used: "\(ServerLoad.bytes(mount.used)) · \(mount.percent)%",
             available: ServerLoad.bytes(mount.available), freeInodes: mount.freeInodes?.formatted() ?? "–")
        }
        let pathWidth = min(180, columnWidth("Mount point", values: mounts.map(\.path)))
        let usedWidth = columnWidth("Used", values: rows.map(\.used))
        let availableWidth = columnWidth("Available", values: rows.map(\.available))
        let inodeWidth = columnWidth("Free inodes", values: rows.map(\.freeInodes))
        let spacing: CGFloat = 12

        return ScrollView {
            Grid(alignment: .leading, horizontalSpacing: spacing, verticalSpacing: 7) {
                GridRow {
                    Text("Mount point").frame(width: pathWidth, alignment: .leading)
                    Text("Used").frame(width: usedWidth, alignment: .trailing)
                    Text("Available").frame(width: availableWidth, alignment: .trailing)
                    Text("Free inodes").frame(width: inodeWidth, alignment: .trailing)
                        .help("Remaining file entries on this file system")
                }
                .foregroundStyle(theme.textMuted.color)
                ForEach(rows, id: \.mount.id) { row in
                    GridRow {
                        Text(row.mount.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(width: pathWidth, alignment: .leading)
                            .help(row.mount.isReadOnly ? "\(row.mount.path) (read-only)" : row.mount.path)
                        Text(row.used)
                            .frame(width: usedWidth, alignment: .trailing)
                            .foregroundStyle((row.mount.isNearlyFull ? theme.ansiYellow : theme.text).color)
                        Text(row.available).frame(width: availableWidth, alignment: .trailing)
                        Text(row.freeInodes).frame(width: inodeWidth, alignment: .trailing)
                            .foregroundStyle((!row.mount.isReadOnly && row.mount.freeInodes == 0 ? theme.ansiYellow : theme.text).color)
                    }
                }
            }
            .padding(spacing)
        }
        .frame(width: pathWidth + usedWidth + availableWidth + inodeWidth + 5 * spacing, alignment: .leading)
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .font(SBFont.ui(12).monospacedDigit())
        .foregroundStyle(theme.text.color)
        .background(theme.elevated.color)
    }

    private func columnWidth(_ heading: String, values: [String]) -> CGFloat {
        let font = SBFont.nsUI(12)
        return ceil(([heading] + values).map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0)
    }
}


/// Files copied on a remote desktop on their way to the Mac's clipboard —
/// from any tab, since the copy is fetched once the user has gone
/// elsewhere, often to another tab.
struct RDPTransferStatusItem: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore

    var body: some View {
        let transfers = connectionStore.connections.compactMap { tab in
            tab.desktop.flatMap { desktop in desktop.download.map { (tab, desktop, $0) } }
        }
        if let (tab, desktop, download) = transfers.first {
            HStack(spacing: 6) {
                switch download.state {
                case .copying:
                    Label(progress(download), systemImage: "arrow.down.doc")
                        .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
                        .foregroundStyle(theme.accent.color)
                        .help("Copying files from \(tab.title) to the Mac's clipboard")
                case .done:
                    Label(download.fileCount == 1 ? "File ready to paste" : "Files ready to paste",
                          systemImage: "checkmark")
                        .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
                        .foregroundStyle(theme.accent.color)
                case .failed(let reason):
                    Label("Copying files failed", systemImage: "exclamationmark.triangle")
                        .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
                        .foregroundStyle(theme.ansiRed.color)
                        .help(reason)
                case .cancelled:
                    EmptyView()
                }
                if download.state != .done {
                    Button { desktop.dismissDownload() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(download.state == .copying ? "Stop copying" : "Dismiss")
                }
            }
            .fixedSize()
            .layoutPriority(2)
        }
    }

    private func progress(_ download: RDPFileDownload) -> String {
        let files = download.fileCount == 1 ? "1 file" : "\(download.fileCount) files"
        guard download.total > 0 else { return "Copying \(files)…" }
        let percent = Int(Double(download.copied) / Double(download.total) * 100)
        return "Copying \(files)… \(min(percent, 100))%"
    }
}

private struct ServerLoadDetails: View {
    enum Section {
        case system, network
    }

    var tab: Connection
    var theme: Theme
    let section: Section
    @State private var processes: String?
    @State private var network: ServerNetworkDetails?
    @State private var loadedNetwork = false
    @State private var showsAllInterfaces = false

    var body: some View {
        if let load = tab.serverLoad {
            let history = tab.serverLoadHistory
            let now = history.last?.time ?? Date()
            VStack(alignment: .leading, spacing: 10) {
                Text(tab.title).font(SBFont.ui(15, .semibold)).lineLimit(1).help(tab.title)
                HStack {
                    Text(ServerLoadPreview.isRequested ? "Test data · 60 s" : "Last 60 seconds")
                    Spacer()
                    if section == .system, let cores = load.logicalCPUs { Text("\(cores) logical CPUs") }
                }
                .foregroundStyle(theme.textMuted.color)

                switch section {
                case .system: system(load, history: history, end: now)
                case .network: networkContent(load, history: history, end: now)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
            .frame(width: 264)
            .fixedSize(horizontal: false, vertical: true)
            .font(SBFont.ui(12).monospacedDigit())
            .foregroundStyle(theme.text.color)
            .background(theme.chrome.color)
            .task {
                switch section {
                case .system: await refreshProcesses()
                case .network: await refreshNetwork()
                }
            }
        }
    }

    @ViewBuilder
    private func system(_ load: ServerLoad, history: [ServerLoad.Reading], end: Date) -> some View {
        chart("CPU", value: load.cpu.map(ServerLoad.percent) ?? "–",
              samples: history.map { ($0.time, $0.cpu) }, end: end, scale: 1)
        detailRow("I/O wait", value: load.ioWait.map(ServerLoad.percent) ?? "–")
            .help("Share of CPU time spent waiting for I/O")
        chart("Memory", value: ServerLoad.percent(load.memoryShare),
              samples: history.map { ($0.time, $0.memory) }, end: end, scale: 1)
        VStack(spacing: 4) {
            detailRow("Available RAM", value: ServerLoad.bytes(load.memoryAvailable))
                .help("RAM available to applications, including reclaimable cache")
            if let swap = load.swap {
                detailRow("Swap used", value: swap.total == 0 ? "Disabled"
                          : "\(ServerLoad.bytes(swap.used)) / \(ServerLoad.bytes(swap.total))")
            }
        }
        VStack(spacing: 4) {
            if load.loadAverage.count == 3 {
                detailRow("Load average",
                          value: load.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: "  "))
            }
            if load.uptime > 0 { detailRow("Uptime", value: ServerLoad.duration(load.uptime)) }
        }
        Divider()
        Text("Processes by CPU").font(SBFont.ui(12, .semibold))
        Text(processes ?? "Loading processes…")
            .font(SBFont.mono(11))
            .lineLimit(7)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle((processes == nil ? theme.textMuted : theme.text).color)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private func networkContent(_ load: ServerLoad, history: [ServerLoad.Reading], end: Date) -> some View {
        let scale = max(1, history.flatMap { [$0.receive ?? 0, $0.send ?? 0] }.max() ?? 1)
        chart("Network received", value: ServerLoad.rate(load.receiveRate),
              samples: history.map { ($0.time, $0.receive) }, end: end, scale: scale)
        chart("Network sent", value: ServerLoad.rate(load.sendRate),
              samples: history.map { ($0.time, $0.send) }, end: end, scale: scale)
        Divider()
        if let network, let primary = network.primaryInterface {
            let expanded = showsAllInterfaces && network.interfaces.count > 1
            HStack(spacing: 8) {
                Text(expanded ? "Active interfaces" : "Primary interface")
                    .font(SBFont.ui(12, .semibold))
                Spacer(minLength: 0)
                if network.interfaces.count > 1 {
                    Button(expanded ? "Show less" : "Show all (\(network.interfaces.count))") {
                        showsAllInterfaces.toggle()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.accent.color)
                }
            }
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(network.interfaces) { interface in
                            networkInterfaceRow(interface)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                networkInterfaceRow(primary)
            }
        } else {
            Text(loadedNetwork
                 ? (network == nil ? "Interface information unavailable" : "No active interfaces")
                 : "Reading interface information…")
                .foregroundStyle(theme.textMuted.color)
        }
    }

    private func networkInterfaceRow(_ interface: ServerNetworkDetails.Interface) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(interface.name).font(SBFont.ui(12, .semibold))
                if interface.isDefault {
                    Text("Default")
                        .font(SBFont.ui(10))
                        .foregroundStyle(theme.accent.color)
                        .help("Interface used by the default route")
                }
                Spacer(minLength: 4)
                Text(interface.linkSpeed ?? "–")
                    .foregroundStyle(theme.textSecondary.color)
                    .help(interface.linkSpeed == nil ? "Link speed unavailable" : "Link speed reported by the interface")
            }
            if interface.addresses.isEmpty {
                Text("No IPv4 address").foregroundStyle(theme.textMuted.color)
            } else {
                Text(interface.addresses.joined(separator: "\n"))
                    .font(SBFont.mono(11))
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(spacing: 6) {
                Text("MAC").foregroundStyle(theme.textMuted.color)
                Text(interface.macAddress ?? "–")
                    .font(SBFont.mono(11))
                    .foregroundStyle(theme.textSecondary.color)
                    .textSelection(.enabled)
            }
        }
    }

    private func refreshProcesses() async {
        if ServerLoadPreview.isRequested {
            processes = ServerLoadPreview.processes
            return
        }
        while !Task.isCancelled {
            let output = try? await tab.sftp?.serverProcessSummary()
            guard !Task.isCancelled else { return }
            let clean = output?.split(whereSeparator: \.isNewline).prefix(7).map { line in
                line.filter { $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } }
            }.joined(separator: "\n") ?? ""
            processes = clean.split(whereSeparator: \.isNewline).count > 1 ? clean : "Process list unavailable"
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    private func refreshNetwork() async {
        if ServerLoadPreview.isRequested {
            network = ServerLoadPreview.network
            loadedNetwork = true
            return
        }
        while !Task.isCancelled {
            let details = try? await tab.sftp?.serverNetworkDetails()
            guard !Task.isCancelled else { return }
            network = details
            loadedNetwork = true
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
    }

    private func detailRow(_ title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 0)
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .foregroundStyle(theme.textSecondary.color)
    }

    private func chart(_ title: String, value: String, samples: [ServerLoad.ChartSample],
                       end: Date, scale: Double) -> some View {
        let visible = ServerLoad.chartSamples(samples, endingAt: end)
        return VStack(spacing: 3) {
            HStack { Text(title); Spacer(); Text(value) }
            GeometryReader { geometry in
                Path { path in
                    var continuesLine = false
                    var previous: Date?
                    for (time, value) in visible {
                        guard let value else { continuesLine = false; continue }
                        let x = min(max(1 - end.timeIntervalSince(time) / ServerLoad.historyDuration, 0), 1)
                        let point = CGPoint(x: x * geometry.size.width,
                                            y: (1 - min(max(value / scale, 0), 1)) * (geometry.size.height - 4) + 2)
                        if continuesLine, let previous, time.timeIntervalSince(previous) < ServerLoad.chartGap {
                            path.addLine(to: point)
                        }
                        else {
                            path.move(to: point)
                            path.addLine(to: CGPoint(x: point.x - 0.1, y: point.y))
                        }
                        previous = time
                        continuesLine = true
                    }
                }
                .stroke(theme.accent.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            .frame(height: 22)
            .clipped()
            .background(theme.inset.color, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
        }
    }
}
