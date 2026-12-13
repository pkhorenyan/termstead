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
                    StatusDot(color: tab.state.isRunning ? theme.accent.color : theme.ansiRed.color)
                    Text(stateLabel(tab.state))
                }

                Text("\(tab.address) · \(tab.keyDescription)")
                    .font(SBFont.mono(11.5))
                    .lineLimit(1)
                    .truncationMode(.middle)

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
private struct ActiveServerLoadItem: View {
    @Environment(\.theme) private var theme
    let tab: Connection

    var body: some View {
        if let load = tab.serverLoad {
            // Offered room before the address, which truncates.
            ServerLoadView(tab: tab, load: load, theme: theme)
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

/// The server in front: CPU, memory, mounted file systems and traffic.
private struct ServerLoadView: View {
    var tab: Connection
    var load: ServerLoad
    var theme: Theme

    @State private var activeDetails: ServerLoadDetails.Section?

    var body: some View {
        HStack(spacing: 0) {
            detailsButton
            ViewThatFits(in: .horizontal) {
                otherMetrics(diskWidth: 250, network: true)
                otherMetrics(diskWidth: 250, network: false)
                otherMetrics(diskWidth: 110, network: false)
            }
        }
        .font(SBFont.ui(11.5).monospacedDigit())
        .accessibilityElement(children: .contain)
    }

    private var detailsButton: some View {
        Button { toggleDetails(.system) } label: {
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
        }
        .buttonStyle(.plain)
        .help("Show server load history")
        .accessibilityLabel("Server load details")
        .popover(isPresented: presentation(for: .system), arrowEdge: .top) {
            ServerLoadDetails(tab: tab, theme: theme, section: .system)
        }
    }

    private func otherMetrics(diskWidth: CGFloat, network: Bool) -> some View {
        HStack(spacing: 0) {
            if !load.fileSystems.isEmpty {
                metricDivider
                DiskDetailsButton(mounts: load.fileSystems, theme: theme) {
                    HStack(spacing: 0) {
                        metricIcon("internaldrive")
                            .padding(.trailing, 3)
                            .accessibilityHidden(true)
                        disks(maxWidth: diskWidth)
                    }
                }
            }
            metricDivider
            networkButton(showsRates: network)
        }
        .fixedSize()
    }

    private func networkButton(showsRates: Bool) -> some View {
        Button { toggleDetails(.network) } label: {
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
        .buttonStyle(.plain)
        .help("Show network details")
        .accessibilityLabel("Network details")
        .popover(isPresented: presentation(for: .network), arrowEdge: .top) {
            ServerLoadDetails(tab: tab, theme: theme, section: .network)
        }
    }

    private func toggleDetails(_ section: ServerLoadDetails.Section) {
        activeDetails = activeDetails == section ? nil : section
    }

    private func presentation(for section: ServerLoadDetails.Section) -> Binding<Bool> {
        Binding(get: { activeDetails == section }, set: { shown in
            if shown { activeDetails = section }
            else if activeDetails == section { activeDetails = nil }
        })
    }

    private func disks(maxWidth: CGFloat) -> some View {
        let valueWidth: CGFloat = 32
        let spacing: CGFloat = 5
        let titleGap: CGFloat = 3
        let font = SBFont.nsUI(11.5)
        let mounts = load.fileSystems.map { fileSystem in
            let title = fileSystem.path == "/" ? "Disk /" : fileSystem.path
            let width = min(ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2, 70)
            return (fileSystem: fileSystem, title: title, titleWidth: width)
        }
        let totalWidth = mounts.reduce(0) { $0 + $1.titleWidth + titleGap + valueWidth + spacing } - spacing
        let overflowWidth = ceil(("+\(mounts.count)" as NSString).size(withAttributes: [.font: font]).width) + 12
        var visibleCount = mounts.count
        if totalWidth > maxWidth {
            var remainingWidth = maxWidth - overflowWidth
            visibleCount = 0
            for mount in mounts {
                let width = mount.titleWidth + titleGap + valueWidth + spacing
                guard width <= remainingWidth else { break }
                remainingWidth -= width
                visibleCount += 1
            }
        }
        let hidden = mounts.dropFirst(visibleCount).map(\.fileSystem)

        return HStack(spacing: spacing) {
            ForEach(mounts.prefix(visibleCount), id: \.fileSystem.id) { mount in
                figure("Disk \(mount.fileSystem.path)", title: mount.title,
                       value: "\(mount.fileSystem.percent)%", valueWidth: valueWidth,
                       titleWidth: mount.titleWidth, spacing: titleGap, warns: mount.fileSystem.percent >= 90)
                    .help(mount.fileSystem.details)
            }
            if !hidden.isEmpty {
                HStack(spacing: 3) {
                    Text(verbatim: "+\(hidden.count)")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle((hidden.contains { $0.percent >= 90 } ? theme.ansiYellow : theme.textMuted).color)
                .frame(width: overflowWidth, alignment: .leading)
            }
        }
        .fixedSize()
        .frame(height: 15)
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
                        valueWidth: CGFloat, titleWidth: CGFloat? = nil, spacing: CGFloat = 3,
                        warns: Bool = false) -> some View {
        HStack(spacing: spacing) {
            if let icon {
                metricIcon(icon)
            }
            if let title {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: titleWidth, alignment: .leading)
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

private struct DiskDetailsButton<Label: View>: View {
    let mounts: [MountedFileSystem]
    let theme: Theme
    @ViewBuilder var label: () -> Label
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show disk details")
        .accessibilityLabel("Disk details")
        .accessibilityValue(mounts.map { "\($0.path) \($0.percent)%" }.joined(separator: ", "))
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            mountTable
        }
    }

    private var mountTable: some View {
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
                            .help(row.mount.path)
                        Text(row.used)
                            .frame(width: usedWidth, alignment: .trailing)
                            .foregroundStyle((row.mount.percent >= 90 ? theme.ansiYellow : theme.text).color)
                        Text(row.available).frame(width: availableWidth, alignment: .trailing)
                        Text(row.freeInodes).frame(width: inodeWidth, alignment: .trailing)
                            .foregroundStyle((row.mount.freeInodes == 0 ? theme.ansiYellow : theme.text).color)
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
            .lineLimit(7, reservesSpace: true)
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

    private func chart(_ title: String, value: String, samples: [(Date, Double?)],
                       end: Date, scale: Double) -> some View {
        VStack(spacing: 3) {
            HStack { Text(title); Spacer(); Text(value) }
            GeometryReader { geometry in
                Path { path in
                    var continuesLine = false
                    var previous: Date?
                    for (time, value) in samples {
                        guard let value else { continuesLine = false; continue }
                        let x = 1 - end.timeIntervalSince(time) / 60
                        guard x >= 0 else { continue }
                        let point = CGPoint(x: x * geometry.size.width,
                                            y: (1 - min(max(value / scale, 0), 1)) * (geometry.size.height - 4) + 2)
                        if continuesLine, let previous, time.timeIntervalSince(previous) < 7 { path.addLine(to: point) }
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
            .background(theme.inset.color, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
        }
    }
}
