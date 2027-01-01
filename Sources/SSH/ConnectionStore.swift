import AppKit
import Observation

/// How the terminal area is divided. Panes are numbered along the rows:
/// left then right, top then bottom.
enum PaneLayout: String, Codable, CaseIterable, Sendable {
    case single, sideBySide, stacked, grid

    var paneCount: Int {
        switch self {
        case .single: 1
        case .sideBySide, .stacked: 2
        case .grid: 4
        }
    }

    /// For "Move to Pane", in this layout's terms.
    func name(ofPane pane: Int) -> String {
        switch self {
        case .single: "Main"
        case .sideBySide: pane == 0 ? "Left" : "Right"
        case .stacked: pane == 0 ? "Top" : "Bottom"
        case .grid: ["Top Left", "Top Right", "Bottom Left", "Bottom Right"][min(pane, 3)]
        }
    }

    var columns: Int { self == .sideBySide || self == .grid ? 2 : 1 }
    private var rows: Int { self == .stacked || self == .grid ? 2 : 1 }

    /// Where a tab in `pane` goes when `source` becomes `target`: to the pane
    /// that covers the same corner of the window, so nothing is closed and
    /// the left column stays on the left.
    static func pane(_ pane: Int, from source: PaneLayout, to target: PaneLayout) -> Int {
        let column = min(pane % source.columns, target.columns - 1)
        let row = min(pane / source.columns, target.rows - 1)
        return row * target.columns + column
    }
}

/// The current panes, the live tabs parked in other workspaces and the
/// saved workspace layouts. TabMemory holds the serializable tab snapshots.
///
/// One store for every pane, each tab carrying its pane's number. Whatever
/// acts on "the tab in front" — the menus, the status bar, the SFTP panel,
/// the sidebar — means the focused pane's, so `active` and `activeID` are
/// that pane's and none of it needed to know there are panes.
@MainActor
@Observable
final class ConnectionStore {
    private(set) var connections: [Connection] = []
    private(set) var layout: PaneLayout = .single
    private(set) var focusedPane = 0
    /// Presentation keeps the pane layout and all background tabs intact.
    var presentsDesktop = false
    /// The tab chosen last in each pane.
    private var activeByPane: [Int: UUID] = [:]

    struct WorkspaceLayout: Codable, Equatable, Sendable {
        var sidebarWidth: Double
        var sidebarHidden: Bool
        var sidebarSide: String
        var sidebarTab: String
        var columns: Double
        var rows: Double
        var localDirectory: String?
    }

    struct Workspace: Codable, Identifiable {
        var id = UUID()
        var name: String
        var memory: TabMemory
        var appearance: WorkspaceLayout
    }

    private struct LiveWorkspace {
        var tabs: [Connection]
        var layout: PaneLayout
        var fronts: [Int: UUID]
        var focus: Int
        var appearance: WorkspaceLayout
    }

    private let unnamedWorkspace = UUID()
    private var parkedWorkspaces: [UUID: LiveWorkspace] = [:]
    private(set) var workspaces: [Workspace] = []
    private(set) var workspaceID: UUID?
    private var workspaceDefaultsKey: String?
    var workspaceName: String? { workspaces.first { $0.id == workspaceID }?.name }
    var allTabs: [Connection] { connections + parkedWorkspaces.values.flatMap(\.tabs) }
    var fileConflictTabs: [Connection] { allTabs.filter(\.hasFileConflict) }

    func workspaceLabel(for tabID: UUID) -> String {
        if connections.contains(where: { $0.id == tabID }) { return workspaceName ?? "Default" }
        guard let key = parkedWorkspaces.first(where: { $0.value.tabs.contains { $0.id == tabID } })?.key else { return "Default" }
        return workspaces.first(where: { $0.id == key })?.name ?? "Default"
    }

    func switchToWorkspace(containing tabID: UUID, appearance: WorkspaceLayout, sessions: SessionStore) -> WorkspaceLayout? {
        guard let key = parkedWorkspaces.first(where: { $0.value.tabs.contains { $0.id == tabID } })?.key else { return nil }
        return switchWorkspace(key == unnamedWorkspace ? nil : key, appearance: appearance, sessions: sessions)
    }

    func loadWorkspaces(key: String?, sessions: SessionStore) {
        guard let key else { return }
        workspaceDefaultsKey = key + ".workspaces"
        if let data = UserDefaults.standard.data(forKey: key + ".workspaces"),
           var saved = try? JSONDecoder().decode([Workspace].self, from: data) {
            // Bind legacy tabs before the session tree can be edited. A missing
            // name must stay unresolved even if it is later reused.
            var migrated = false
            for index in saved.indices {
                for tab in saved[index].memory.tabs.indices {
                    guard let name = saved[index].memory.tabs[tab].sessionID,
                          saved[index].memory.tabs[tab].sessionIdentity == nil else { continue }
                    saved[index].memory.tabs[tab].sessionIdentity = sessions.session(name)?.persistentID ?? UUID()
                    migrated = true
                }
            }
            workspaces = saved
            if migrated { persistWorkspaces() }
        }
    }

    private func persistWorkspaces() {
        guard let key = workspaceDefaultsKey,
              let data = try? JSONEncoder().encode(workspaces) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    func saveWorkspace(name: String, appearance: WorkspaceLayout) {
        let workspace = Workspace(name: name, memory: TabMemory(self), appearance: appearance)
        if let previous = workspaceID {
            parkedWorkspaces[previous] = nil
        }
        workspaceID = workspace.id
        workspaces.append(workspace)
        persistWorkspaces()
    }

    func restoreWorkspaceIdentity(_ id: UUID?) {
        workspaceID = workspaces.contains(where: { $0.id == id }) ? id : nil
    }

    func updateWorkspace(appearance: WorkspaceLayout) {
        guard let index = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        workspaces[index].memory = TabMemory(self)
        workspaces[index].appearance = appearance
        persistWorkspaces()
    }

    func renameWorkspace(_ id: UUID, name: String) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[index].name = name
        persistWorkspaces()
    }

    func deleteWorkspace(_ id: UUID) {
        if let parked = parkedWorkspaces[id], !canCloseTabs(parked.tabs) { return }
        // The current workspace becomes unnamed; its tabs remain open.
        if workspaceID == id {
            resetBroadcast()
            workspaceID = nil
            if let unnamed = parkedWorkspaces.removeValue(forKey: unnamedWorkspace) {
                for tab in unnamed.tabs {
                    tab.pane = PaneLayout.pane(tab.pane, from: unnamed.layout, to: layout)
                    connections.append(tab)
                }
                updateLoadWatches()
            }
        }
        if let parked = parkedWorkspaces.removeValue(forKey: id) {
            for tab in parked.tabs {
                tab.close()
                forgetForwards(ofClosed: tab)
            }
        }
        workspaces.removeAll { $0.id == id }
        persistWorkspaces()
    }

    func switchWorkspace(_ id: UUID?, appearance: WorkspaceLayout, sessions: SessionStore) -> WorkspaceLayout? {
        guard id != workspaceID, id == nil || workspaces.contains(where: { $0.id == id }) else { return nil }
        let destination = id ?? unnamedWorkspace
        let previous = workspaceID ?? unnamedWorkspace
        parkedWorkspaces[previous] = LiveWorkspace(tabs: connections, layout: layout,
            fronts: activeByPane, focus: focusedPane, appearance: appearance)
        for tab in connections { tab.watchesLoad = false }
        resetBroadcast()
        presentsDesktop = false
        connections = []
        activeByPane = [:]
        layout = .single
        focusedPane = 0
        workspaceID = id
        if let parked = parkedWorkspaces.removeValue(forKey: destination) {
            connections = parked.tabs
            layout = parked.layout
            activeByPane = parked.fronts
            focusedPane = parked.focus
            updateLoadWatches()
            return parked.appearance
        }
        if let workspace = workspaces.first(where: { $0.id == id }) {
            workspace.memory.reopen(in: self, sessions: sessions, preservesSidebar: true)
            return workspace.appearance
        }
        var empty = appearance
        empty.localDirectory = nil
        return empty
    }

    /// The focused pane's tab in front. Setting it brings that tab forward in
    /// its own pane and focuses the pane.
    var activeID: UUID? {
        get { activeByPane[focusedPane] }
        set {
            if let id = newValue, let tab = connections.first(where: { $0.id == id }) {
                if tab.pane != focusedPane {
                    paneLog.debug("focus pane \(self.focusedPane, privacy: .public) → \(tab.pane, privacy: .public) with tab \(tab.title, privacy: .public)")
                }
                activeByPane[tab.pane] = id
                focusedPane = tab.pane
            } else {
                activeByPane[focusedPane] = nil
            }
            updateLoadWatches()
        }
    }
    /// Settings ▸ "Show server load". Only the tab in front is watched: the
    /// status bar shows no other, and each watch is a process here and a
    /// shell loop on the server.
    var watchesServerLoad = false {
        didSet { updateLoadWatches() }
    }

    /// The tab a snippet goes to: the one in front, while its program runs.
    /// A remote desktop has no shell to type into.
    var snippetTarget: Connection? {
        guard let tab = active, tab.state.isRunning, tab.kind.hasTerminal else { return nil }
        return tab
    }

    /// Typed into the tab in front — and, with broadcast input on, into the
    /// other panes as well — which then has the keyboard, to go on from there.
    func send(_ snippet: Snippet) {
        guard let tab = snippetTarget else { return }
        let variables = snippet.variables
        guard !variables.isEmpty else {
            deliver(snippet, to: tab)
            return
        }
        guard let window = tab.terminalView.window ?? NSApp.keyWindow, window.attachedSheet == nil else { return }
        let targets = broadcastTargets(from: tab).map(\.id)
        SnippetArgumentPrompt.present(in: window, title: snippet.name, variables: variables,
                                      destination: tab.title, otherTerminals: targets.count) { [weak self, weak tab] values in
            guard let self, let tab, self.snippetTarget === tab,
                  self.broadcastTargets(from: tab).map(\.id) == targets else { return }
            self.deliver(snippet.fillingVariables(values), to: tab)
        }
    }

    private func deliver(_ snippet: Snippet, to tab: Connection) {
        tab.terminalView.sendSnippet(snippet)
        tab.terminalView.window?.makeFirstResponder(tab.terminalView)
    }

    /// Settings ▸ Logs: where tabs write their logs.
    var logFolder = ThemeStore.defaultLogFolder

    func startLog(_ connection: Connection) { connection.startLog(in: logFolder) }

    /// Settings ▸ "Reconnect when the connection drops", for every tab.
    var reconnectsAutomatically = false {
        didSet { for connection in allTabs { connection.reconnectsAutomatically = reconnectsAutomatically } }
    }

    private func updateLoadWatches() {
        let front = active?.id
        for connection in connections {
            connection.watchesLoad = watchesServerLoad && connection.id == front
        }
    }

    var active: Connection? { active(in: focusedPane) }

    /// A pane's tabs, in the order its strip shows them.
    func tabs(in pane: Int) -> [Connection] {
        connections.filter { $0.pane == pane }
    }

    /// The pane's tab in front: the one chosen there last, else its first.
    func active(in pane: Int) -> Connection? {
        let tabs = tabs(in: pane)
        return tabs.first { $0.id == activeByPane[pane] } ?? tabs.first
    }

    /// A click in the pane, its terminal taking the keyboard, or ⌘] / ⌘[.
    func focus(pane: Int) {
        guard (0..<layout.paneCount).contains(pane), pane != focusedPane else { return }
        paneLog.debug("focus pane \(self.focusedPane, privacy: .public) → \(pane, privacy: .public)")
        focusedPane = pane
        updateLoadWatches()
    }

    /// ⌘] and ⌘[: the next or previous pane, round the ends.
    func focusPane(offset: Int) {
        let count = layout.paneCount
        focus(pane: ((focusedPane + offset) % count + count) % count)
    }

    // MARK: - Broadcast input

    /// Typing goes to every visible pane's tab in front, not only the focused
    /// one (⌥⌘I, the button beside the layouts). Split layouts only.
    private(set) var isBroadcasting = false
    /// Panes left out of it: they keep their own input.
    private(set) var broadcastExcluded: Set<Int> = []

    var canBroadcast: Bool {
        (0..<layout.paneCount).filter { supportsBroadcastInput(in: $0) }.count >= 2
    }

    private func resetBroadcast() {
        isBroadcasting = false
        broadcastExcluded = []
    }

    func supportsBroadcastInput(in pane: Int) -> Bool {
        guard let tab = active(in: pane) else { return false }
        return tab.kind.hasTerminal && tab.kind != .serial && tab.kubernetesShell == nil
    }

    func toggleBroadcast() {
        isBroadcasting = canBroadcast && !isBroadcasting
        paneLog.debug("broadcast input \(self.isBroadcasting ? "on" : "off", privacy: .public)")
        keepBroadcastFocus()
    }

    func toggleBroadcast(pane: Int) {
        guard supportsBroadcastInput(in: pane) else { return }
        if broadcastExcluded.contains(pane) {
            broadcastExcluded.remove(pane)
        } else {
            // Hand the keyboard to a remaining recipient if the source leaves the group.
            let nextSource = pane == focusedPane ? active.flatMap { broadcastTargets(from: $0).first } : nil
            broadcastExcluded.insert(pane)
            if let nextSource { focus(pane: nextSource.pane) }
        }
    }

    /// An empty pane in focus has no terminal to take the keyboard: the other
    /// panes showed that they take input, and what was typed went nowhere.
    private func keepBroadcastFocus() {
        guard isBroadcasting, active(in: focusedPane)?.kind.hasTerminal != true,
              let pane = (0..<layout.paneCount).first(where: receivesBroadcast) else { return }
        focus(pane: pane)
    }

    /// The pane takes broadcast input: on, split, not left out, and with a
    /// tab in front.
    func receivesBroadcast(pane: Int) -> Bool {
        // Typing reaches a terminal; a remote desktop takes keys, not text.
        isBroadcasting && layout.paneCount > 1 && !broadcastExcluded.contains(pane)
            && supportsBroadcastInput(in: pane)
    }

    /// Whether typing now reaches this pane: the focused one, and with
    /// broadcast the others taking it — unless the focused pane is left out,
    /// and then what is typed stays there.
    func typingReaches(pane: Int) -> Bool {
        pane == focusedPane || (receivesBroadcast(pane: focusedPane) && receivesBroadcast(pane: pane))
    }

    /// Where input typed into `source` goes besides `source` itself: the
    /// other included panes' tabs in front, still connected. Nothing when the
    /// source's own pane is left out, or the source is not in front there.
    func broadcastTargets(from source: Connection) -> [Connection] {
        guard receivesBroadcast(pane: source.pane), active(in: source.pane) === source else { return [] }
        return (0..<layout.paneCount).compactMap { pane in
            guard pane != source.pane, receivesBroadcast(pane: pane),
                  let front = active(in: pane), front.state.isRunning else { return nil }
            return front
        }
    }

    var terminalSearchTargets: [Connection] {
        guard let source = active, source.kind.hasTerminal else { return [] }
        return [source] + broadcastTargets(from: source)
    }

    func broadcast(_ data: ArraySlice<UInt8>, from source: Connection) {
        for target in broadcastTargets(from: source) {
            target.terminalView.receiveBroadcast(data)
        }
    }

    /// Switches the layout. Nothing is closed: tabs of a pane that goes move
    /// to the pane covering the same corner (`PaneLayout.pane`). A new pane
    /// starts empty and takes the focus, so the next session opens there.
    func setLayout(_ new: PaneLayout) {
        guard new != layout else { return }
        let old = layout
        let wasFocused = focusedPane
        var fronts: [Int: UUID] = [:]
        // The focused pane's tab last, so it wins where panes merge.
        for pane in (0..<old.paneCount).filter({ $0 != wasFocused }) + [wasFocused] {
            if let front = active(in: pane) { fronts[PaneLayout.pane(pane, from: old, to: new)] = front.id }
        }
        for connection in connections {
            connection.pane = PaneLayout.pane(connection.pane, from: old, to: new)
        }
        layout = new
        activeByPane = fronts
        // Pane numbers mean other panes now; one pane has nothing to broadcast to.
        broadcastExcluded = []
        if new.paneCount < 2 { isBroadcasting = false }
        let mapped = PaneLayout.pane(wasFocused, from: old, to: new)
        if new.paneCount > old.paneCount {
            focusedPane = (0..<new.paneCount).first { tabs(in: $0).isEmpty } ?? mapped
        } else {
            focusedPane = mapped
        }
        updateLoadWatches()
    }

    /// Only the current workspace can bring a tab forward. A reused label
    /// must not select a still-running tab for a deleted host.
    func liveTab(for session: Session) -> Connection? {
        connections.first { $0.belongs(to: session) && $0.state.isRunning && !$0.isTunnelOnly }
    }

    /// Double-click, Return, "Connect": brings the session's running tab to the
    /// front if there is one, and only otherwise opens another. `newTab` always
    /// opens another — a second shell on the same server is a normal thing to want.
    func connect(sessionID: String, in store: SessionStore, newTab: Bool = false,
                 oneTimePassword: String? = nil, oneTimeKubeconfig: String? = nil) {
        guard let session = store.session(sessionID) else { return }
        if !newTab, let existing = liveTab(for: session) {
            activeID = existing.id
            return
        }
        let connection = makeConnection(for: session)
        add(connection)
        start(connection, session: session, in: store, oneTimePassword: oneTimePassword,
              oneTimeKubeconfig: oneTimeKubeconfig)
    }

    private func makeConnection(for session: Session) -> Connection {
        Connection(sessionID: session.id, title: session.id, address: session.statusAddress,
                   keyDescription: Self.keyDescription(for: session), kind: session.kind,
                   sessionIdentity: session.persistentID)
    }

    private func start(_ connection: Connection, session: Session, in store: SessionStore,
                       oneTimePassword: String?, oneTimeKubeconfig: String?) {
        // Before it starts, so the log has the login too.
        if session.kind == .kubernetes {
            connection.startKubernetes(lab: SessionStore.kubeconfigForLab(session), config: oneTimeKubeconfig)
            return
        }
        if session.kind == .s3 {
            do {
                let tunnel = session.jumps.isEmpty ? nil : try Self.tunnelPlan(for: session, in: store)
                connection.startS3(session, tunnel: tunnel)
            } catch {
                connection.fail(String(describing: error))
            }
            return
        }
        if session.logs { startLog(connection) }
        if session.kind == .serial {
            connection.startSerial(session)
            return
        }
        if session.kind == .telnet {
            do {
                let tunnel = session.jumps.isEmpty ? nil : try Self.tunnelPlan(for: session, in: store)
                connection.startTelnet(host: session.host, port: session.port,
                                       lineEnding: session.telnetLineEnding, tunnel: tunnel)
            } catch {
                connection.fail(String(describing: error))
            }
            return
        }
        if session.vault != nil {
            do {
                let plan = session.kind.usesSSHAuthentication ? try Self.launchPlan(for: session, in: store)
                    : session.jumps.isEmpty ? nil : try Self.tunnelPlan(for: session, in: store)
                connection.startVault(session, plan: plan)
                if session.kind == .vnc { configureVNCFileAccess(connection, session: session, in: store) }
            } catch {
                connection.fail(String(describing: error))
            }
            return
        }
        if session.kind == .rdp || session.kind == .vnc {
            let password = KeychainStore.shared.secret(for: SSHLaunch.sessionPasswordAccount(session.id)) ?? ""
            do {
                let tunnel = session.jumps.isEmpty ? nil : try Self.tunnelPlan(for: session, in: store)
                if session.kind == .vnc {
                    connection.start(VNCLaunch(session: session, password: password), tunnel: tunnel)
                    configureVNCFileAccess(connection, session: session, in: store)
                } else {
                    connection.start(RDPLaunch(session: session, password: password), tunnel: tunnel)
                }
            } catch {
                connection.fail(String(describing: error))
            }
            return
        }
        do {
            connection.start(try Self.launchPlan(for: session, in: store), oneTimePassword: oneTimePassword)
        } catch {
            connection.fail(String(describing: error))
        }
    }

    /// The saved SSH account supplies SFTP beside the VNC desktop, without an
    /// extra terminal tab or a remote clipboard helper.
    private func configureVNCFileAccess(_ connection: Connection, session: Session, in store: SessionStore) {
        if let access = session.vnc.fileAccess {
            do {
                let plan = try Self.vncFileAccessPlan(for: session, in: store)
                connection.configureFileAccess(plan, title: "\(access.user)@\(plan.target.host)")
            } catch {
                connection.configureFileAccess(nil, problem: "Could not start SSH file access: \(error)")
            }
            return
        }
        guard let id = session.vnc.fileSSHSessionID else {
            connection.configureFileAccess(nil)
            return
        }
        guard let ssh = store.sessions.values.first(where: { $0.persistentID == id && $0.kind == .ssh }) else {
            connection.configureFileAccess(nil, problem: "The SSH session saved for file access is missing. Choose one in VNC Session Settings.")
            return
        }
        do {
            let plan = try Self.launchPlan(for: ssh, in: store)
            connection.configureFileAccess(plan, title: ssh.id)
        } catch {
            connection.configureFileAccess(nil, problem: "Could not start SSH file access: \(error)")
        }
    }

    static func vncFileAccessPlan(for session: Session, in store: SessionStore) throws -> SSHLaunchPlan {
        guard let access = session.vnc.fileAccess else {
            throw SSHLaunchError.invalid(field: "SSH file access", value: "disabled")
        }
        var ssh = Session(id: "vnc-files-\(session.persistentID?.uuidString ?? session.id)",
                          user: access.user, host: access.host.isEmpty ? session.host : access.host,
                          port: access.port, icon: .server, auth: access.auth,
                          keyPath: access.keyPath, jumps: session.jumps)
        ssh.persistentID = session.persistentID
        var plan = Self.withDevelopmentPrefix(try SSHLaunch.plan(for: ssh, sessions: store.sessions,
                                                                 reuseTargetAuthForJumps: false))
        if let identity = session.persistentID {
            let account = SSHLaunch.vncFilePasswordAccount(identity)
            plan.target.passwordAccount = account
            for index in plan.hops.indices where plan.hops[index].passwordAccount == SSHLaunch.sessionPasswordAccount(ssh.id) {
                plan.hops[index].passwordAccount = account
            }
        }
        return plan
    }

    func refreshVNCFileAccess(sessionID: String, in store: SessionStore) {
        guard let session = store.session(sessionID), session.kind == .vnc else { return }
        for connection in allTabs where connection.belongs(to: session) && connection.state.isRunning {
            configureVNCFileAccess(connection, session: session, in: store)
        }
    }

    static func launchPlan(for session: Session, in store: SessionStore) throws -> SSHLaunchPlan {
        withDevelopmentPrefix(try SSHLaunch.plan(for: session, sessions: store.sessions))
    }

    /// The ssh an RDP or Telnet session reaches its server through.
    static func tunnelPlan(for session: Session, in store: SessionStore) throws -> SSHLaunchPlan {
        withDevelopmentPrefix(try SSHLaunch.plan(tunnelFor: session, sessions: store.sessions))
    }

    private static func withDevelopmentPrefix(_ plan: SSHLaunchPlan) -> SSHLaunchPlan {
        var plan = plan
        // Development hook: `-sb-ssh-prefix <file>` puts that file's ssh
        // options first — trust settings for a throwaway test server, so
        // a launched copy can connect to one without a host-key prompt.
        // Launch arguments only; they never persist.
        if let path = UserDefaults.standard.string(forKey: "sb-ssh-prefix"),
           let prefix = try? String(contentsOfFile: path, encoding: .utf8) {
            plan.config = prefix + "\n" + plan.config
        }
        return plan
    }

    func reconnectableTabs(for session: Session) -> [Connection] {
        allTabs.filter { $0.belongs(to: session) && !$0.isTunnelOnly }
    }

    /// Save without reconnecting also applies to parked and disconnected tabs.
    func refreshSSHForwarding(sessionID: String, in store: SessionStore) {
        guard let session = store.session(sessionID) else { return }
        let tabs = reconnectableTabs(for: session).filter { $0.kind == .ssh }
        guard !tabs.isEmpty else { return }
        let saved = session.kind == .ssh ? try? SSHLaunch.plan(for: session, sessions: store.sessions) : nil
        for tab in tabs { tab.refreshSSHForwarding(from: saved) }
    }

    /// Replace each tab in its existing slot and retain the selection in every pane.
    func reconnect(sessionID: String, in store: SessionStore, oneTimePassword: String? = nil,
                   oneTimeKubeconfig: String? = nil) {
        guard let session = store.session(sessionID) else { return }
        let old = reconnectableTabs(for: session)
        guard !old.isEmpty else {
            connect(sessionID: sessionID, in: store, newTab: true, oneTimePassword: oneTimePassword,
                    oneTimeKubeconfig: oneTimeKubeconfig)
            return
        }
        var replacements: [UUID: Connection] = [:]
        for previous in old {
            let fresh = makeConnection(for: session)
            configureTab(fresh)
            fresh.pane = previous.pane
            previous.close()
            replacements[previous.id] = fresh
        }
        func replace(in tabs: inout [Connection], fronts: inout [Int: UUID]) {
            for index in tabs.indices {
                let previous = tabs[index]
                guard let fresh = replacements[previous.id] else { continue }
                tabs[index] = fresh
                if fronts[previous.pane] == previous.id { fronts[previous.pane] = fresh.id }
            }
        }
        replace(in: &connections, fronts: &activeByPane)
        for key in Array(parkedWorkspaces.keys) {
            guard var parked = parkedWorkspaces[key] else { continue }
            replace(in: &parked.tabs, fronts: &parked.fronts)
            parkedWorkspaces[key] = parked
        }
        for previous in old {
            if let fresh = replacements[previous.id] {
                start(fresh, session: session, in: store, oneTimePassword: oneTimePassword,
                      oneTimeKubeconfig: oneTimeKubeconfig)
            }
        }
        updateLoadWatches()
    }

    /// A session's name is its id, so a rename has to follow it into the tabs:
    /// otherwise they lose their group colour and stop counting as the
    /// session's live connection.
    func renameSession(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        for connection in everyConnection {
            connection.renameSessionAccount(from: oldID, to: newID)
        }
        for id in Array(tunnelLaunches.keys) {
            tunnelLaunches[id]?.plan.renameSessionAccount(from: oldID, to: newID)
        }
        for connection in allTabs where connection.sessionID == oldID && !connection.isTunnelOnly {
            connection.sessionID = newID
            connection.title = newID
        }
        for index in workspaces.indices {
            for tab in workspaces[index].memory.tabs.indices
                where workspaces[index].memory.tabs[tab].sessionID == oldID {
                workspaces[index].memory.tabs[tab].sessionID = newID
            }
        }
        persistWorkspaces()
        renameTunnels(from: oldID, to: newID)
    }

    /// A quick connection: an address and nothing else, not saved.
    func connect(address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let connection = Connection(sessionID: nil, title: trimmed, address: trimmed,
                                    keyDescription: "key: ssh default")
        add(connection)
        do {
            connection.start(try SSHLaunch.plan(forAddress: trimmed))
        } catch {
            connection.fail(String(describing: error))
        }
    }

    /// A shell on this Mac, in a tab like any other: broadcast input, Find
    /// and the panes work in it as in a server's.
    func openLocalTerminal() {
        let shell = (Connection.loginShell as NSString).lastPathComponent
        let connection = Connection(sessionID: nil, title: "Local", address: "This Mac",
                                    keyDescription: shell, isLocalShell: true)
        add(connection)
        connection.startLocalShell()
    }

    func canCloseTabs(_ tabs: [Connection]) -> Bool {
        tabs.allSatisfy { $0.kubernetes?.manifestWindow?.canClose() != false }
    }

    func close(_ id: UUID) {
        guard let index = connections.firstIndex(where: { $0.id == id }) else {
            for key in Array(parkedWorkspaces.keys) {
                guard var parked = parkedWorkspaces[key],
                      let closing = parked.tabs.first(where: { $0.id == id }) else { continue }
                guard canCloseTabs([closing]) else { return }
                parked.tabs.removeAll { $0.id == id }
                if parked.fronts[closing.pane] == id { parked.fronts[closing.pane] = nil }
                parkedWorkspaces[key] = parked
                closing.close()
                forgetForwards(ofClosed: closing)
                return
            }
            return
        }
        let closing = connections[index]
        guard canCloseTabs([closing]) else { return }
        closing.close()
        detach(closing)
        updateLoadWatches()
        forgetForwards(ofClosed: closing)
    }

    // MARK: - Port forwarding (see ConnectionStore+Forwarding.swift)

    /// Each tunnel's state, per session, while port forwarding is on for it.
    var forwardStates: [String: [UUID: ForwardState]] = [:]
    /// What each session's port forwarding was started with, to start one
    /// of its tunnels again.
    var tunnelLaunches: [String: TunnelLaunch] = [:]
    /// One connection per running tunnel, ssh `-N` and no shell. Not tabs —
    /// until one needs the user, see `showTunnelConnection`.
    var tunnels: [Connection] = []

    /// Takes a tab out of the list. If it was in front in its pane, its
    /// neighbour there comes forward: the one on the right, as browsers do,
    /// else the one on the left.
    private func detach(_ tab: Connection) {
        let siblings = tabs(in: tab.pane)
        let position = siblings.firstIndex { $0.id == tab.id } ?? 0
        let wasInFront = active(in: tab.pane)?.id == tab.id
        connections.removeAll { $0.id == tab.id }
        guard wasInFront else { return }
        let rest = tabs(in: tab.pane)
        activeByPane[tab.pane] = rest.indices.contains(position) ? rest[position].id : rest.last?.id
        keepBroadcastFocus()
    }

    /// Brings forward the tab `offset` places along from the one in front, in
    /// the focused pane, wrapping round at either end as Safari's tabs do.
    func showTab(offset: Int) {
        let tabs = tabs(in: focusedPane)
        guard tabs.count > 1, let front = active,
              let index = tabs.firstIndex(where: { $0.id == front.id }) else { return }
        let count = tabs.count
        activeID = tabs[((index + offset) % count + count) % count].id
    }

    /// Moves a tab along its pane's strip, to the slot it is dragged to.
    /// `index` counts that pane's tabs only.
    func move(_ id: UUID, to index: Int) {
        guard let moving = connections.first(where: { $0.id == id }) else { return }
        let siblings = tabs(in: moving.pane)
        guard let from = siblings.firstIndex(where: { $0.id == id }),
              siblings.indices.contains(index), from != index else { return }
        let target = siblings[index].id
        connections.removeAll { $0.id == id }
        guard let at = connections.firstIndex(where: { $0.id == target }) else { return }
        connections.insert(moving, at: from < index ? at + 1 : at)
    }

    /// Moves a tab into another pane, before that pane's tab at `index` or
    /// last, and brings it forward there: the pane takes the focus.
    func move(_ id: UUID, toPane pane: Int, at index: Int? = nil) {
        guard (0..<layout.paneCount).contains(pane),
              let moving = connections.first(where: { $0.id == id }) else { return }
        guard moving.pane != pane else {
            if let index { move(id, to: min(index, tabs(in: pane).count - 1)) }
            return
        }
        detach(moving)
        moving.pane = pane
        let target = tabs(in: pane)
        if let index, target.indices.contains(index),
           let at = connections.firstIndex(where: { $0.id == target[index].id }) {
            connections.insert(moving, at: at)
        } else {
            connections.append(moving)
        }
        activeID = id
    }

    /// A tab with ssh still running ends a session someone may be using; an
    /// exited one has nothing left to lose.
    func needsCloseConfirmation(_ id: UUID, setting: Bool) -> Bool {
        setting && connections.contains { $0.id == id && $0.state.isRunning }
    }

    var liveCount: Int { (allTabs + tunnels).filter(\.state.isRunning).count }

    func closeActive() {
        guard let id = active?.id else { return }
        close(id)
    }

    func closeAll() {
        guard canCloseTabs(allTabs) else { return }
        for connection in allTabs + tunnels { connection.close() }
        parkedWorkspaces.removeAll()
        connections.removeAll()
        tunnels.removeAll()
        forwardStates = [:]
        tunnelLaunches = [:]
        activeByPane = [:]
        updateLoadWatches()
    }

    /// Told when a tab's ssh has logged in to its server.
    @ObservationIgnored var onLogin: (@MainActor (Connection) -> Void)?

    private func configureTab(_ connection: Connection) {
        wire(connection)
        connection.reconnectsAutomatically = reconnectsAutomatically
        connection.onInput = { [weak self, weak connection] data in
            guard let self, let connection else { return }
            self.broadcast(data, from: connection)
        }
        connection.onPaste = { [weak self, weak connection] text in
            guard let self, let connection else { return }
            for target in self.broadcastTargets(from: connection) {
                target.terminalView.receivePaste(text)
            }
        }
    }

    func add(_ connection: Connection) {
        configureTab(connection)
        connection.pane = focusedPane
        connections.append(connection)
        activeID = connection.id
    }

    /// How the tab logs in, for the status bar. The bare file name read as
    /// just another word ("termstead-lab" — a host? a user?), so it says "key".
    static func keyDescription(for session: Session) -> String {
        if let vault = session.vault {
            return session.kind.label + (vault.signsKey ? " · Vault SSH Cert" : " · Vault")
        }
        return switch (session.kind, session.auth) {
        case (.kubernetes, _): "Cluster"
        case (.s3, _): "S3 · " + (session.s3Options?.region ?? "us-east-1")
        case (.rdp, _): "RDP"
        case (.vnc, _): "VNC"
        case (.serial, _): "Serial · \(session.serialOptions?.baud ?? 9600) baud"
        case (.telnet, _): "not encrypted"
        case (.sftp, .password): "SFTP · password"
        case (.ssh, .password): "password"
        case (.ssh, .key), (.sftp, .key):
            // An empty path leaves the choice to ssh: agent and default keys.
            (session.kind == .sftp ? "SFTP · " : "")
                + (session.keyPath.isEmpty ? "key: ssh default" : "key: " + (session.keyPath as NSString).lastPathComponent)
        }
    }
}
