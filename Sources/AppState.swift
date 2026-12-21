import SwiftUI

/// Whether a developer launched this copy: a Debug build, or any `-sb-*`
/// argument (`-sb-sample YES`, a route…). Only then is there a Debug menu —
/// it loads sample data and can clear every session without asking, which a
/// user must never meet.
enum DevelopmentLaunch {
    static var isActive: Bool {
        #if DEBUG
        return true
        #else
        return isActive(arguments: UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain))
        #endif
    }

    static func isActive(arguments: [String: Any]) -> Bool {
        arguments.keys.contains { $0.hasPrefix("sb-") }
    }
}

/// Window-level UI state: which form is up and the contents of the
/// quick-connect field. Open tabs live in `ConnectionStore`.
@MainActor
@Observable
final class AppState {
    enum Route: Identifiable {
        case newSession(parentGroupID: String?)
        case sessionSettings(id: String)
        case portForwarding(sessionID: String)
        case newGroup(parentGroupID: String?)
        case groupSettings(id: String)
        case quickConnect
        /// `nil` for a new snippet.
        case snippet(id: UUID?)
        case sessionTransfer(SessionTransferSheet.Mode)
        case s3Versions(path: String, deletedOnly: Bool, browser: FileBrowser, revision: UUID)
        case fileProperties(file: RemoteFile, browser: FileBrowser, revision: UUID)

        var id: String {
            switch self {
            case .newSession(let parent): "newSession:\(parent ?? "-")"
            case .sessionSettings(let id): "sessionSettings:\(id)"
            case .portForwarding(let id): "portForwarding:\(id)"
            case .newGroup(let parent): "newGroup:\(parent ?? "-")"
            case .groupSettings(let id): "groupSettings:\(id)"
            case .quickConnect: "quickConnect"
            case .snippet(let id): "snippet:\(id?.uuidString ?? "-")"
            case .sessionTransfer(let mode): "sessionTransfer:\(mode.id)"
            case .s3Versions(let path, let deleted, _, let revision): "s3Versions:\(revision):\(deleted):\(path)"
            case .fileProperties(let file, _, let revision): "fileProperties:\(revision):\(file.id)"
            }
        }
    }

    var route: Route?
    enum WorkspaceAction: Equatable {
        case save, update
        case select(UUID?)
        case rename(UUID)
        case delete(UUID)
        case showTransfer(UUID)
    }

    var workspaceAction: WorkspaceAction?
    /// A tab waiting for "Close the connection?" to be answered.
    var pendingClose: UUID?
    /// Several tabs to close at once ("Close Other Tabs"), waiting on the
    /// same confirmation as one.
    var pendingCloseGroup: [UUID]?
    /// The tabs from the last quit have been dealt with for this launch.
    @ObservationIgnored var didReopenTabs = false

    /// Where each pane's tab strip, and each tab, sits in the window
    /// (SwiftUI's global space: top-left origin), for dragging a tab from one
    /// pane to another. Not observed: only a drag reads them.
    @ObservationIgnored var paneStrips: [Int: CGRect] = [:]
    @ObservationIgnored var tabFrames: [UUID: CGRect] = [:]
    /// The pane whose strip a dragged tab is over, highlighted until it drops.
    var dropPane: Int?
    /// A dragged tab carried off its own strip: a copy of it follows the
    /// pointer (`TabGhostLayer`) while the tab itself waits, faded, in its
    /// slot. Set when the pointer leaves the strip, not on every move.
    var carriedTab: CarriedTab?
    /// Where the pointer is while a tab is carried, in global space. Apart
    /// from `carriedTab` so that only the ghost redraws as it moves, not
    /// every strip.
    var carryPoint: CGPoint = .zero

    struct CarriedTab: Equatable {
        var id: UUID
        /// Where in the tab it was grabbed, so it does not jump to the pointer.
        var grab: CGSize
        var size: CGSize
    }
    /// The Appearance window is up, and app-modal.
    var isAppearanceOpen = false
    /// Something modal is up; menu commands that would reach past it are off.
    var isModalOpen: Bool { route != nil || isAppearanceOpen }
    var quickConnect: String = ""
    /// Set when ⌘K should move focus into the quick-connect field.
    var quickConnectFocusToken: Int = 0

    /// Development hook: `open Termstead.app --args -sb-route newSession` lands
    /// straight on a screen that otherwise needs clicking to reach. Reads the
    /// argument domain, so no parsing is needed.
    func applyLaunchRoute() -> String? {
        guard let name = UserDefaults.standard.string(forKey: "sb-route") else { return nil }
        switch name {
        case "newSession": route = .newSession(parentGroupID: "web")
        case "newGroup": route = .newGroup(parentGroupID: "web")
        case "sessionSettings":
            // `-sb-session <name>` picks which one to open.
            let target = UserDefaults.standard.string(forKey: "sb-session") ?? "prod-web-01"
            route = .sessionSettings(id: target)
        case "portForwarding":
            route = .portForwarding(sessionID: UserDefaults.standard.string(forKey: "sb-session") ?? "prod-web-01")
        case "quickConnect": route = .quickConnect
        case "snippet": route = .snippet(id: nil)
        case "exportSessions": route = .sessionTransfer(.export(groupID: nil))
        case "importSessions": route = .sessionTransfer(.importFile(groupID: UserDefaults.standard.string(forKey: "sb-group")))
        case "groupSettings":
            // `-sb-group <id>` picks which one.
            route = .groupSettings(id: UserDefaults.standard.string(forKey: "sb-group") ?? "web")
        // `empty` needs nothing here: the store already started empty, see
        // `SessionStorage`.
        default: break
        }
        return name
    }

    func focusQuickConnect() { quickConnectFocusToken &+= 1 }

    /// What the sidebar shows: the session tree, or the active tab's files.
    enum SidebarTab: String, CaseIterable, Identifiable {
        case sessions, files, snippets
        var id: String { rawValue }
        /// MobaXterm's names, since the rail copies MobaXterm's.
        var label: String {
            switch self {
            case .sessions: "Sessions"
            case .files: "SFTP"
            case .snippets: "Snippets"
            }
        }
        var symbol: String {
            switch self {
            case .sessions: "server.rack"
            case .files: "folder"
            case .snippets: "text.badge.plus"
            }
        }
    }

    var sidebarTab: SidebarTab = .sessions
    var focusedFileBrowser: FileBrowser?
    let localFiles = FileBrowser(localFiles: LocalFiles())

    /// The sidebar can be put away (View ▸ Hide Sidebar, ⌘B, or the button
    /// beside the window's name), leaving the whole window to the terminals.
    /// Remembered across launches.
    var isSidebarHidden = false {
        didSet { defaults.set(isSidebarHidden, forKey: AppState.sidebarHiddenKey) }
    }

    static let sidebarHiddenKey = "sidebar.hidden"

    /// Where the remembered parts live. Tests pass a domain of their own:
    /// they run inside the app, and the real one holds whatever was last
    /// chosen — a hidden sidebar left a test window without one.
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isSidebarHidden = defaults.bool(forKey: Self.sidebarHiddenKey)
    }

    func searchBrowser(in store: ConnectionStore) -> FileBrowser? {
        guard let tab = store.active else { return nil }
        if !isSidebarHidden, sidebarTab == .files, let browser = focusedFileBrowser,
           browser.connectionID == tab.id || (browser === localFiles && tab.kind.isFileBrowser) {
            return browser
        }
        if let browser = focusedFileBrowser, browser.connectionID == tab.id,
           tab.kind.isFileBrowser {
            return browser
        }
        return tab.kind.isFileBrowser ? tab.fileBrowser : nil
    }

    @discardableResult
    func openContextFind(in store: ConnectionStore) -> Bool {
        guard !isModalOpen else { return false }
        if let browser = searchBrowser(in: store) {
            guard browser.canSearchFiles else { return false }
            browser.searchFocusRequested = true
            return true
        }
        guard store.active?.kind.hasTerminal == true else { return false }
        openFind()
        return true
    }

    func showLocalFiles() {
        sidebarTab = .files
        if isSidebarHidden { isSidebarHidden = false }
    }

    /// A standalone SFTP session opens the Mac's files beside the remote tab.
    /// Other sessions switch from Sessions only if their first folder loads.
    func showFiles(afterLoginOf connection: Connection, in store: ConnectionStore,
                   opensFilesAfterLogin: Bool = true) async {
        guard store.active === connection, !connection.preservesSidebarOnLogin else { return }
        if connection.kind.isFileBrowser {
            guard connection.isLoggedIn else { return }
            showLocalFiles()
            return
        }
        guard opensFilesAfterLogin, sidebarTab == .sessions else { return }
        guard await connection.fileBrowser.loadAfterLogin(),
              sidebarTab == .sessions, store.active === connection else { return }
        sidebarTab = .files
    }

    // MARK: - Import from ~/.ssh/config

    struct ImportReport: Equatable {
        var title: String
        var detail: String
    }

    var importReport: ImportReport?
    private(set) var isImporting = false

    /// `ssh -G` runs once per host, so the lookups happen off the main actor.
    func importSSHConfig(into store: SessionStore,
                         configPath: String = SSHConfigImport.defaultConfigPath) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        let resolved = await BlockingWork.wait {
            SSHConfigImport.resolve(SSHConfigImport.aliases(configPath: configPath))
        }
        let result = store.importSessions(resolved.map(\.session))
        importReport = Self.report(found: resolved.count, added: result.added)
    }

    static func report(found: Int, added: Int) -> ImportReport {
        func hosts(_ count: Int) -> String { count == 1 ? "1 host" : "\(count) hosts" }
        if found == 0 {
            return ImportReport(title: "No hosts found in ~/.ssh/config",
                                detail: "Only Host entries with a plain name are imported; patterns such as * are not.")
        }
        if added == 0 {
            return ImportReport(title: "Nothing new to import",
                                detail: "All \(hosts(found)) in ~/.ssh/config are already in the sidebar.")
        }
        let skipped = found - added
        let rest = skipped == 0 ? "" : " \(hosts(skipped)) already in the sidebar \(skipped == 1 ? "was" : "were") left as they are."
        return ImportReport(title: "Imported \(hosts(added))",
                            detail: "They are in the “SSH config” group and connect with your ssh config’s own settings.\(rest)")
    }

    // MARK: - Find in the terminal

    enum FindStatus: Equatable { case idle, found(Int), notFound }

    var isFindOpen = false
    var findQuery = ""
    var findCaseSensitive = false
    private(set) var findStep = 0
    var findStatus: FindStatus = .idle
    /// Bumped by ⌘F so the bar takes focus again when it is already open.
    var findFocusToken = 0
    /// Keep track of highlights without retaining closed terminal tabs.
    @ObservationIgnored private let searchedTerminals = NSHashTable<SSHTerminalView>.weakObjects()

    func openFind() {
        paneLog.debug("find opened")
        isFindOpen = true
        findFocusToken &+= 1
    }

    /// `upward` searches toward older output, which is where anything worth
    /// finding in a terminal usually is — so it is what Return and ⌘G do.
    func find(in terminals: [SSHTerminalView], upward: Bool) {
        guard !terminals.isEmpty, !findQuery.isEmpty else { return }
        for previous in searchedTerminals.allObjects where !terminals.contains(where: { $0 === previous }) {
            previous.endFind()
            searchedTerminals.remove(previous)
        }
        var matches = 0
        for terminal in terminals {
            searchedTerminals.add(terminal)
            if terminal.find(findQuery, upward: upward, caseSensitive: findCaseSensitive) { matches += 1 }
        }
        findStep &+= 1
        findStatus = matches > 0 ? .found(matches) : .notFound
    }

    /// Refresh the result and the number of matching panes together, without
    /// moving the selection when a command prints more output.
    func recountFind(in terminals: [SSHTerminalView]) async -> (total: Int, current: Int?)? {
        let query = findQuery, sensitive = findCaseSensitive, step = findStep
        guard !terminals.isEmpty, !query.isEmpty else { return nil }
        let revisions = terminals.map(\.searchBufferRevision)
        var total = 0, matches = 0
        var current: Int?
        for terminal in terminals {
            guard let count = await terminal.searchMatchCount(query, caseSensitive: sensitive) else { return nil }
            total += count.total
            if count.total > 0 { matches += 1 }
            if terminals.count == 1 { current = count.current }
        }
        guard !Task.isCancelled, findQuery == query, findCaseSensitive == sensitive,
              findStep == step, terminals.map(\.searchBufferRevision) == revisions else { return nil }
        if findStatus != .idle {
            findStatus = matches > 0 ? .found(matches) : .notFound
        }
        return (total, current)
    }

    func clearFindResults() {
        for terminal in searchedTerminals.allObjects { terminal.endFind() }
        searchedTerminals.removeAllObjects()
        findStatus = .idle
    }

    func previewFind(in terminals: [SSHTerminalView]) {
        clearFindResults()
        guard !findQuery.isEmpty else { return }
        for terminal in terminals {
            searchedTerminals.add(terminal)
            terminal.highlightFind(findQuery, caseSensitive: findCaseSensitive)
        }
    }

    func closeFind() {
        isFindOpen = false
        clearFindResults()
    }

    /// Closes a tab, or asks first when it still has a live session.
    func requestClose(_ id: UUID, in connections: ConnectionStore, confirm: Bool) {
        if connections.needsCloseConfirmation(id, setting: confirm) {
            pendingClose = id
        } else {
            connections.close(id)
        }
    }

    /// One question for the lot, asked only if any of them is still live.
    func requestClose(_ ids: [UUID], in connections: ConnectionStore, confirm: Bool) {
        guard !ids.isEmpty else { return }
        if ids.contains(where: { connections.needsCloseConfirmation($0, setting: confirm) }) {
            pendingCloseGroup = ids
        } else {
            ids.forEach(connections.close)
        }
    }
}
