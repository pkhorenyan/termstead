import Foundation

/// The tabs open when Termstead quit, for Settings ▸ Terminal ▸ Window ▸
/// "Reopen tabs at launch".
///
/// The real and sample session trees use separate snapshots.
struct TabMemory: Codable, Equatable, Sendable {
    struct Tab: Codable, Equatable, Sendable {
        /// A saved session, by name.
        var sessionID: String?
        /// Older snapshots only had a name. Once bound, never fall back to that name.
        var sessionIdentity: UUID?
        /// A quick connection's address, as it was typed.
        var address: String?
        /// A shell on this Mac.
        var local: Bool?
        /// The pane it was in; `nil` before there were panes, and for the first.
        var pane: Int?
        var remoteDirectory: String?
    }

    var workspaceID: UUID?
    var workspaceAppearance: ConnectionStore.WorkspaceLayout?
    var tabs: [Tab]
    /// Which of them was in front, in the focused pane.
    var active: Int?
    /// `nil` in lists saved before there were panes: one pane.
    var layout: PaneLayout?
    /// Every pane's tab in front, as indexes into `tabs`.
    var fronts: [Int]?
    /// Also records focus when the pane is empty.
    var focusedPane: Int?

    static let key = "window.openTabs"
    static let sampleKey = "window.sampleOpenTabs"

    init(tabs: [Tab], active: Int?, layout: PaneLayout? = nil, fronts: [Int]? = nil, focusedPane: Int? = nil) {
        self.tabs = tabs
        self.active = active
        self.layout = layout
        self.fronts = fronts
        self.focusedPane = focusedPane
    }

    @MainActor
    init(_ store: ConnectionStore) {
        // A tunnel connection shown as a tab is no shell to reopen: port
        // forwarding is started by hand, and would come back as a terminal.
        let all = store.connections.filter { !$0.isTunnelOnly && $0.kubernetesShell == nil }
        workspaceID = store.workspaceID
        tabs = all.map { connection in
            var tab = connection.isLocalShell ? Tab(local: true)
                : connection.sessionID.map { Tab(sessionID: $0, sessionIdentity: connection.sessionIdentity) }
                    ?? Tab(address: connection.address)
            tab.pane = connection.pane == 0 ? nil : connection.pane
            tab.remoteDirectory = connection.rememberedFileDirectory
            return tab
        }
        active = store.active.flatMap { front in all.firstIndex { $0.id == front.id } }
        layout = store.layout == .single ? nil : store.layout
        let fronts = (0..<store.layout.paneCount).compactMap { pane in
            store.active(in: pane).flatMap { front in all.firstIndex { $0.id == front.id } }
        }
        self.fronts = store.layout == .single ? nil : fronts
        focusedPane = store.layout == .single ? nil : store.focusedPane
    }

    func save(to defaults: UserDefaults, key: String = Self.key) {
        guard !tabs.isEmpty || workspaceID != nil, let data = try? JSONEncoder().encode(self) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(data, forKey: key)
    }

    static func load(from defaults: UserDefaults, key: String = Self.key) -> TabMemory? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(TabMemory.self, from: $0) }
    }

    /// The tabs that can still be opened: a session deleted since is skipped,
    /// and the tab in front is counted among what is left.
    @MainActor
    func reopenable(in sessions: SessionStore) -> TabMemory {
        var kept: [Tab] = []
        var renumbered: [Int: Int] = [:]
        for (index, var tab) in tabs.enumerated() {
            if let identity = tab.sessionIdentity {
                guard let session = sessions.sessions.values.first(where: { $0.persistentID == identity }) else { continue }
                tab.sessionID = session.id
            } else if let id = tab.sessionID, sessions.session(id) == nil { continue }
            if tab.sessionID == nil, tab.local != true, (tab.address ?? "").isEmpty { continue }
            renumbered[index] = kept.count
            kept.append(tab)
        }
        return TabMemory(tabs: kept, active: active.flatMap { renumbered[$0] }, layout: layout,
                         fronts: fronts?.compactMap { renumbered[$0] }, focusedPane: focusedPane)
    }

    /// Opens the tabs again, in their panes and order, with the same ones in
    /// front and the same pane focused.
    @MainActor
    func reopen(in connections: ConnectionStore, sessions: SessionStore, preservesSidebar: Bool = false) {
        let plan = reopenable(in: sessions)
        let layout = plan.layout ?? .single
        connections.setLayout(layout)
        var opened: [UUID] = []
        for tab in plan.tabs {
            connections.focus(pane: min(tab.pane ?? 0, layout.paneCount - 1))
            if tab.local == true {
                connections.openLocalTerminal()
            } else if let id = tab.sessionID {
                // A new tab each time: two tabs on one session stay two.
                connections.connect(sessionID: id, in: sessions, newTab: true)
            } else if let address = tab.address {
                connections.connect(address: address)
            }
            if let last = connections.connections.last {
                last.initialFileDirectory = tab.remoteDirectory
                last.preservesSidebarOnLogin = preservesSidebar
                opened.append(last.id)
            }
        }
        for front in plan.fronts ?? [] where opened.indices.contains(front) {
            connections.activeID = opened[front]
        }
        // The focused pane's last, so it ends up focused.
        if let front = plan.active, opened.indices.contains(front) {
            connections.activeID = opened[front]
        }
        if let pane = plan.focusedPane {
            connections.focus(pane: pane)
        }
    }
}
