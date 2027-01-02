import SwiftUI

/// One status bar popover for SSH tunnels and Kubernetes port forwards,
/// including forwards owned by tabs in other workspaces.
struct TunnelStatusItem: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore

    @State private var isOpen = false

    var body: some View {
        let sessions = connectionStore.sessionsWithTunnels
        let clusters = connectionStore.allTabs.filter { tab in
            guard let browser = tab.kubernetes else { return false }
            return !browser.forwards.isEmpty || browser.portPod != nil
        }
        let pending = clusters.first { $0.kubernetes?.portPod != nil || $0.kubernetes?.showForwards == true }
        if !sessions.isEmpty || !clusters.isEmpty {
            let states = sessions.flatMap { (connectionStore.forwardStates[$0] ?? [:]).values }
            let forwards = clusters.flatMap { $0.kubernetes?.forwards ?? [] }
            let running = states.filter { $0 == .running }.count + forwards.filter(\.isActive).count
            let failed = states.contains { if case .failed = $0 { true } else { false } }
                || forwards.contains(where: \.hasFailed)
            Button { isOpen.toggle() } label: {
                Label("\(running)", systemImage: "arrow.left.arrow.right")
                    .labelStyle(InlineIconLabelStyle(spacing: 5, iconSize: 10))
                    .foregroundStyle((failed ? theme.ansiRed : running > 0 ? theme.accent : theme.textMuted).color)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .layoutPriority(2)
            .help(running == 1 ? "1 tunnel running" : "\(running) tunnels running")
            .accessibilityLabel(running == 1 ? "1 tunnel running" : "\(running) tunnels running")
            .onChange(of: pending?.id, initial: true) { _, id in
                if id != nil { isOpen = true }
            }
            .onDisappear { isOpen = false }
            .onChange(of: isOpen) { _, open in
                if !open {
                    for tab in clusters {
                        tab.kubernetes?.showForwards = false
                        tab.kubernetes?.portPod = nil
                    }
                }
            }
            .popover(isPresented: $isOpen, arrowEdge: .top) {
                TunnelList(sessions: sessions, clusters: clusters)
                    .environment(\.theme, theme)
            }
        }
    }
}

private struct TunnelList: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(AppState.self) private var appState

    var sessions: [String]
    var clusters: [Connection]

    private var dividerColor: RGB {
        theme.isDark && theme.id != Theme.highContrast.id ? theme.borderStrong : theme.border
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // A line between sessions: with several forwarding, their
                // tunnels otherwise read as one list.
                ForEach(Array(sessions.enumerated()), id: \.element) { index, id in
                    if index > 0 { Divider1(dividerColor) }
                    section(id)
                }
                ForEach(clusters) { tab in
                    if let browser = tab.kubernetes {
                        if !sessions.isEmpty || tab.id != clusters.first?.id { Divider1(dividerColor) }
                        clusterSection(tab, browser: browser)
                    }
                }
            }
            .padding(14)
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
        .frame(width: Self.width)
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.elevated.color)
    }

    private func clusterSection(_ tab: Connection, browser: KubernetesBrowser) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(tab.title).font(SBFont.ui(13, .semibold)).foregroundStyle(theme.text.color)
                    .lineLimit(1)
                Spacer()
                if !browser.forwards.isEmpty {
                    small("Stop All") {
                        for forward in browser.forwards { browser.stop(forward) }
                    }
                }
            }
            if let resource = browser.portPod {
                PortForm(model: browser, resource: resource) { browser.portPod = nil }
                    .id(resource.id)
            }
            ForEach(browser.forwards) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.label).font(SBFont.ui(12)).foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1).truncationMode(.middle).help(item.label)
                    HStack(spacing: 8) {
                        Text("\(item.address) → \(String(item.remote))")
                            .font(SBFont.mono(12)).foregroundStyle(theme.text.color)
                        Spacer()
                        if let url = item.browserURL {
                            Button { NSWorkspace.shared.open(url) } label: {
                                Image(systemName: "arrow.up.right.square")
                            }
                            .help("Open in Browser").accessibilityLabel("Open in Browser")
                        }
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.address, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                        .help("Copy local address").accessibilityLabel("Copy local address")
                        small("Stop") { browser.stop(item) }
                    }
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 24, horizontalPadding: 7,
                                                      fontSize: 11.5, filled: true))
                    Text(item.status).font(SBFont.ui(11.5))
                        .foregroundStyle((item.hasFailed ? theme.ansiRed : item.isActive ? theme.accent : theme.textMuted).color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func section(_ id: String) -> some View {
        let forwards = connectionStore.launchedForwards(of: id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(id)
                    .font(SBFont.ui(13, .semibold))
                    .foregroundStyle(theme.text.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                small("Stop All") { connectionStore.stopTunnels(sessionID: id) }
                small("Edit") { appState.route = .portForwarding(sessionID: id) }
            }

            ForEach(forwards) { forward in
                row(forward, of: id)
            }
        }
    }

    /// The tunnel, its state, and Stop / Start right beside the state; a
    /// failure's reason on a line below.
    private func row(_ forward: PortForward, of id: String) -> some View {
        let state = connectionStore.forwardState(forward.id, of: id)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(forward.summary)
                    .font(SBFont.mono(12))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .frame(width: Self.summaryWidth, alignment: .leading)
                if let state {
                    ForwardStateLabel(state: state, showsReason: false)
                        .frame(width: Self.stateWidth, alignment: .leading)
                    let running = state == .running || state == .opening
                    // Stop also while opening: a login that hangs ends here.
                    // One width for both words, so the column does not shift.
                    Button {
                        connectionStore.setForward(forward.id, of: id, running: !running)
                    } label: {
                        Text(running ? "Stop" : "Start").frame(width: 40)
                    }
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 24, horizontalPadding: 6,
                                                      fontSize: 11.5, filled: true))
                    if state == .running, let url = forward.browserURL {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 24, horizontalPadding: 7,
                                                          fontSize: 11.5, filled: true))
                        .help("Open \(url.absoluteString) in the browser")
                        .accessibilityLabel("Open in Browser")
                    }
                } else {
                    Text("Not open")
                        .font(SBFont.ui(12))
                        .foregroundStyle(theme.textMuted.color)
                }
                Spacer(minLength: 0)
            }
            if case .failed(let reason)? = state {
                Text(reason)
                    .font(SBFont.ui(11.5))
                    .foregroundStyle(theme.ansiRed.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Self.summaryWidth + 8)
            }
        }
    }

    /// The tunnel's own column, "server 29000 → localhost:2280" included.
    private static let summaryWidth: CGFloat = 210
    /// The columns and nothing more: summary, state, Stop, Open in Browser,
    /// with the padding either side. A wider list left a band of nothing on
    /// the right.
    private static let width: CGFloat = 14 + summaryWidth + 8 + stateWidth + 8 + 52 + 8 + 26 + 14

    /// Wide enough for "● Opening…", the longest state.
    private static let stateWidth: CGFloat = 92

    private func small(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(SecondaryButtonStyle(theme: theme, height: 24, horizontalPadding: 9,
                                              fontSize: 11.5, filled: true))
    }
}

private struct PortForm: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    let resource: KubernetesResource
    let dismiss: () -> Void
    @State private var local = "8080"
    @State private var remote = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Forward port · " + resource.namespace + "/" + resource.name)
                .font(SBFont.ui(13)).foregroundStyle(theme.text.color)
                .lineLimit(1).truncationMode(.middle)
            FormField(label: "Local port · 127.0.0.1") {
                SBTextField(text: $local, placeholder: "8080", font: SBFont.mono(13))
            }
            FormField(label: "Remote port") {
                SBTextField(text: $remote, placeholder: "80", font: SBFont.mono(13))
            }
            if let error {
                Text(error).foregroundStyle(theme.ansiRed.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: dismiss)
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 28))
                Button("Start") {
                    do {
                        try model.forward(resource, local: Int(local) ?? 0, remote: Int(remote) ?? 0)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .buttonStyle(PrimaryButtonStyle(theme: theme, height: 28))
            }
        }
        .padding(.vertical, 6)
        .onAppear { remote = resource.ports.first.map(String.init) ?? "" }
    }
}
