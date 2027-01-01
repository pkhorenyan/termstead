import SwiftUI

@main
struct TermsteadApp: App {
    @State private var themeStore = ThemeStore()
    @State private var storage: SessionStorage
    @State private var sessionStore: SessionStore
    @State private var snippetStore: SnippetStore
    @State private var appState = AppState()
    @State private var connectionStore = ConnectionStore()
    @State private var updater = AppUpdater()
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    static let appearanceWindowID = "appearance"

    init() {
        // No AppKit window restoration. Window frames are kept by `FrameKeeper`,
        // and restored state did harm: a saved state with no windows in it
        // brought the app up with no window at all, and a restored Settings
        // window came back modal before anything else could be used.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        SBFont.verifyBundledFonts()
        let storage = SessionStorage.forThisLaunch()
        _storage = State(initialValue: storage)
        _sessionStore = State(initialValue: storage.makeStore())
        _snippetStore = State(initialValue: SnippetStore.forThisLaunch(storage))
    }

    var body: some Scene {
        WindowGroup("Termstead") {
            MainView()
                .background(SessionAutosave(storage: storage))
                .onAppear {
                    TransferNotifications.shared.start()
                    let state = appState
                    TransferNotifications.shared.onOpen = { [weak state] id in
                        state?.workspaceAction = .showTransfer(id)
                        let window = NSApp.windows.first { window in
                            window.titlebarAccessoryViewControllers.contains {
                                $0.identifier?.rawValue == "sb.titlebar.actions"
                            }
                        }
                        window?.deminiaturize(nil)
                        window?.makeKeyAndOrderFront(nil)
                    }
                    appDelegate.connectionStore = connectionStore
                    appDelegate.themeStore = themeStore
                    appDelegate.appState = appState
                    appDelegate.tabMemoryKey = storage.tabMemoryKey
                }
                .environment(themeStore)
                .environment(sessionStore)
                .environment(snippetStore)
                .environment(storage)
                .environment(connectionStore)
                .environment(appState)
                .environment(\.theme, themeStore.current)
                // WindowConfigurator sets the minimum for the whole window.
                // A second height minimum here also needs room for the titlebar.
                .frame(minWidth: Metrics.minWindowSize.width)
        }
        .defaultSize(width: Metrics.defaultWindowSize.width,
                     height: Metrics.defaultWindowSize.height)
        .windowStyle(.hiddenTitleBar)
        .commands {
            commands
            S3FileCommands()
        }

        // A plain Window rather than a Settings scene: the Settings window
        // keeps its own opaque titlebar, and this screen draws its own chrome.
        // Titled Settings: it holds the terminal's behaviour as well as the
        // look. The id keeps its old name so saved frames still apply.
        Window("Settings", id: Self.appearanceWindowID) {
            AppearanceView()
                .environment(sessionStore)
                .environment(themeStore)
                .environment(appState)
                .environment(\.theme, themeStore.current)
        }
        .windowStyle(.hiddenTitleBar)
        // Sized by its content (which scrolls), so it cannot be dragged taller
        // than the settings need or shorter than the footer.
        .windowResizability(.contentSize)
    }

    /// A form or Appearance is app-modal, but whether a SwiftUI menu command honours that is
    /// not documented, so everything that would reach past the form is
    /// switched off while one is up.
    private var formIsOpen: Bool { appState.isModalOpen }

    /// Find searches a terminal's text; a remote desktop has none to search.
    private var activeIsTerminal: Bool { connectionStore.active?.kind.hasTerminal == true }

    /// The tab in front's remote desktop, while it is on screen.
    private var activeDesktop: RDPDesktop? {
        connectionStore.active?.desktop.flatMap { $0.phase == .showing ? $0 : nil }
    }

    private var activeVNC: VNCDesktop? {
        connectionStore.active?.vnc.flatMap { $0.phase == .showing ? $0 : nil }
    }

    private var canSendRemoteKeys: Bool { activeDesktop != nil || activeVNC?.viewOnly == false }

    /// Next and previous tab go round the focused pane's tabs only.
    private var focusedTabCount: Int { connectionStore.tabs(in: connectionStore.focusedPane).count }

    @CommandsBuilder
    private var commands: some Commands {
        // The stock item, with the website and the source added to the panel.
        CommandGroup(replacing: .appInfo) {
            Button("About Termstead") { AboutPanel.show() }
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.isActive || formIsOpen)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: Self.appearanceWindowID) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(formIsOpen)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Session…") { appState.route = .newSession(parentGroupID: nil) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(formIsOpen)
            Button("New Group…") { appState.route = .newGroup(parentGroupID: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(formIsOpen)
            Divider()
            Menu("Workspaces") {
                Button("Save Current Workspace…") { appState.workspaceAction = .save }
                if !connectionStore.workspaces.isEmpty {
                    if connectionStore.workspaceID != nil {
                        Button("Update Workspace") { appState.workspaceAction = .update }
                    }
                    Divider()
                    Button("Default") { appState.workspaceAction = .select(nil) }
                        .disabled(connectionStore.workspaceID == nil)
                    ForEach(connectionStore.workspaces) { workspace in
                        Button(workspace.name) { appState.workspaceAction = .select(workspace.id) }
                            .disabled(connectionStore.workspaceID == workspace.id)
                    }
                    Divider()
                    Menu("Manage Workspaces") {
                        ForEach(connectionStore.workspaces) { workspace in
                            Menu(workspace.name) {
                                Button("Rename…") { appState.workspaceAction = .rename(workspace.id) }
                                Button("Delete…") { appState.workspaceAction = .delete(workspace.id) }
                            }
                        }
                    }
                    ForEach(connectionStore.fileConflictTabs) { tab in
                        Button("Resolve File Conflict: \(connectionStore.workspaceLabel(for: tab.id)) / \(tab.title)") {
                            appState.workspaceAction = .showTransfer(tab.id)
                        }
                    }
                }
            }
            .disabled(formIsOpen)
            Divider()
            Button("Import Sessions…") { appState.route = .sessionTransfer(.importFile(groupID: sessionStore.selectedGroupID)) }
                .disabled(formIsOpen || appState.isImporting)
            Button("Export Sessions…") { appState.route = .sessionTransfer(.export(groupID: nil)) }
                .disabled(formIsOpen || sessionStore.sessions.isEmpty)
            Button("Import from ~/.ssh/config") {
                Task { await appState.importSSHConfig(into: sessionStore) }
            }
            .disabled(formIsOpen || appState.isImporting)
            Divider()
            Button("Show Local Edits in Finder") {
                do {
                    try FileManager.default.createDirectory(at: FileBrowser.editsDirectory,
                        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    NSWorkspace.shared.open(FileBrowser.editsDirectory)
                } catch {
                    NSApp.presentError(error)
                }
            }
            .disabled(formIsOpen)
        }
        // Replace the stock Find submenu, which drives SwiftTerm's own find bar.
        // Next goes up, into older output, as in iTerm2.
        CommandGroup(replacing: .textEditing) {
            Button(appState.searchBrowser(in: connectionStore) == nil ? "Find…" : "Find Files…") {
                appState.openContextFind(in: connectionStore)
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(formIsOpen || (appState.searchBrowser(in: connectionStore) == nil && !activeIsTerminal))
            let searchesGroup = appState.searchBrowser(in: connectionStore) == nil
                && connectionStore.terminalSearchTargets.count > 1
            Button(searchesGroup ? "Find in Broadcast Panes…" : "Find in Active Pane…") {
                appState.openContextFind(in: connectionStore)
            }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(formIsOpen || (appState.searchBrowser(in: connectionStore) == nil && !activeIsTerminal))
            Button("Find Next") { appState.find(in: connectionStore.terminalSearchTargets.map(\.terminalView), upward: true) }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!activeIsTerminal || appState.findQuery.isEmpty || formIsOpen)
            Button("Find Previous") { appState.find(in: connectionStore.terminalSearchTargets.map(\.terminalView), upward: false) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!activeIsTerminal || appState.findQuery.isEmpty || formIsOpen)
        }
        // The active tab only, as in Terminal and iTerm2; the size every tab
        // starts at is in Settings. ⌘= reaches "Bigger" through
        // `AppDelegate.plusForEquals`.
        CommandGroup(after: .toolbar) {
            // ⌘B toggles the sidebar without consuming the terminal's ⌃B.
            Button(appState.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar") {
                appState.isSidebarHidden.toggle()
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(formIsOpen)
            Divider()
            Button("Bigger") { zoom(by: 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!canZoom(by: 1))
            Button("Smaller") { zoom(by: -1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!canZoom(by: -1))
            // In a remote desktop the same keys zoom it (`RDPDesktop.zoom`).
            if let desktop = connectionStore.active?.desktop {
                Button("Default Zoom") { desktop.resetZoom() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(desktop.zoomOverride == 0 || formIsOpen)
            } else if let desktop = connectionStore.active?.vnc {
                Button("Fit Desktop to Tab") { desktop.setZoom(0) }
                    .keyboardShortcut("0", modifiers: .command).disabled(formIsOpen)
                Menu("Desktop Scale") {
                    ForEach(VNCDesktop.zoomSteps, id: \.self) { percent in
                        Button("\(percent)%") { desktop.setZoom(percent) }
                    }
                    Divider()
                    Button("Custom Scale…") { desktop.asksScale = true }
                }.disabled(formIsOpen)
                Menu("Server Resolution…") {
                    Text("Changes the shared server desktop for all viewers.")
                    ForEach([800, 900, 1080, 1440], id: \.self) { height in
                        let width = [800: 1280, 900: 1440, 1080: 1920, 1440: 2560][height]!
                        Button("\(width) × \(height)") {
                            desktop.requestResolution(width: width, height: height)
                        }
                    }
                    if let message = desktop.resizeMessage { Text(message) }
                }.disabled(!desktop.supportsResize || desktop.viewOnly || formIsOpen)
            } else {
                Button("Default Font Size") { connectionStore.active?.fontSize = nil }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(!activeIsTerminal || connectionStore.active?.fontSize == nil || formIsOpen)
            }
            Divider()
            Button(connectionStore.presentsDesktop ? "Exit Full Screen Tab" : "Full Screen Tab") {
                let presenting = connectionStore.presentsDesktop
                connectionStore.presentsDesktop.toggle()
                if let window = NSApp.keyWindow,
                   window.styleMask.contains(.fullScreen) == presenting { window.toggleFullScreen(nil) }
            }
            .keyboardShortcut("f", modifiers: [.command, .control, .option])
            .disabled(formIsOpen || (!connectionStore.presentsDesktop && connectionStore.active?.vnc == nil))
            // ⌘D and ⇧⌘D as in iTerm2; the same four layouts as the buttons
            // beside the gear.
            ForEach(PaneLayout.allCases, id: \.self) { layout in
                let button = Button(layout.title) { connectionStore.setLayout(layout) }
                    .disabled(formIsOpen || connectionStore.layout == layout)
                switch layout {
                case .sideBySide: button.keyboardShortcut("d", modifiers: .command)
                case .stacked: button.keyboardShortcut("d", modifiers: [.command, .shift])
                default: button
                }
            }
            // ⌥⌘I, as iTerm2's "Broadcast Input to All Panes".
            Button(connectionStore.isBroadcasting ? "Stop Broadcasting Input" : "Broadcast Input") {
                connectionStore.toggleBroadcast()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled((!connectionStore.canBroadcast && !connectionStore.isBroadcasting) || formIsOpen)
            // ⌘] and ⌘[, as iTerm2 moves between its split panes.
            Button("Next Pane") { connectionStore.focusPane(offset: 1) }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(connectionStore.layout == .single || formIsOpen)
            Button("Previous Pane") { connectionStore.focusPane(offset: -1) }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(connectionStore.layout == .single || formIsOpen)
            Divider()
        }
        // No help book, so no "Termstead Help": the stock item only says help
        // isn't available. The Help menu keeps macOS's own menu search.
        CommandGroup(replacing: .help) {}
        // The stock File ▸ Close took ⌘W, and SwiftUI quietly dropped the
        // shortcut from Close Tab: ⌘W closed the main window, leaving the app
        // running with no window. Settings and the forms close on ⌘W by
        // themselves (`FormWindow`, `AppearanceView`).
        CommandGroup(replacing: .saveItem) {}
        CommandMenu("Session") {
            // No bare Return shortcut: the terminal needs that key.
            Button("Connect") { connectSelected() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(sessionStore.selectedID == nil || formIsOpen)
            Button("Session Settings…") {
                if let id = sessionStore.selectedID { appState.route = .sessionSettings(id: id) }
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(sessionStore.selectedID == nil || formIsOpen)
            Divider()
            Button("Quick Connect…") {
                // The first-launch screen has the field inline; otherwise the form.
                if connectionStore.connections.isEmpty {
                    appState.focusQuickConnect()
                } else {
                    appState.route = .quickConnect
                }
            }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(formIsOpen)
            Button("New Tab…") { appState.route = .quickConnect }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(formIsOpen)
            Button("New Local Terminal") { connectionStore.openLocalTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(formIsOpen)
            Button("Close Tab") {
                if let id = connectionStore.active?.id {
                    appState.requestClose(id, in: connectionStore,
                                          confirm: themeStore.confirmClosingConnection)
                }
            }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(connectionStore.active == nil || formIsOpen)
            Divider()
            Menu("Snippets") {
                // ⌃⌥1 to ⌃⌥9 for the first nine: ⌘1… are left free, as tabs'
                // numbers in other terminals, and ⌃2 or ⌃6 alone are keys
                // for the program in the terminal (⌃6 is nvim's last file).
                ForEach(Array(snippetStore.snippets.prefix(9).enumerated()), id: \.element.id) { index, snippet in
                    Button(snippet.name) { connectionStore.send(snippet) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.control, .option])
                        .disabled(connectionStore.snippetTarget == nil || formIsOpen)
                }
                ForEach(snippetStore.snippets.dropFirst(9)) { snippet in
                    Button(snippet.name) { connectionStore.send(snippet) }
                        .disabled(connectionStore.snippetTarget == nil || formIsOpen)
                }
                if !snippetStore.snippets.isEmpty { Divider() }
                Button("New Snippet…") { appState.route = .snippet(id: nil) }
                    .disabled(formIsOpen)
                Button("Show Snippets") {
                    appState.isSidebarHidden = false
                    appState.sidebarTab = .snippets
                }
            }
            if connectionStore.active == nil || activeIsTerminal {
                Button(connectionStore.active?.isLogging == true ? "Stop Logging" : "Start Logging") {
                    guard let tab = connectionStore.active else { return }
                    if tab.isLogging { tab.stopLog() } else { connectionStore.startLog(tab) }
                }
                    .disabled(connectionStore.active == nil || formIsOpen)
                Button("Show Log in Finder") {
                    if let url = connectionStore.active.flatMap({ $0.log?.url ?? $0.lastLogURL }) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                    .disabled(connectionStore.active.flatMap({ $0.log?.url ?? $0.lastLogURL }) == nil || formIsOpen)
            }
            Divider()
            // Keys a Mac keeps for itself, for the remote desktop in front.
            if let desktop = activeVNC {
                VNCSpecialKeysMenu(desktop: desktop)
                    .disabled(desktop.viewOnly || formIsOpen)
            }
            Button("Send Ctrl+Alt+Del") {
                activeDesktop?.sendControlAltDelete()
                activeVNC?.sendControlAltDelete()
            }
                .disabled(!canSendRemoteKeys || formIsOpen)
            Button("Send Windows Key") {
                activeDesktop?.sendWindowsKey()
                activeVNC?.sendWindowsKey()
            }
                .disabled(!canSendRemoteKeys || formIsOpen)
            Divider()
            // ⇧⌘[ and ⇧⌘], as in Safari, Terminal and Xcode. Declared as the
            // characters those keys type, "{" and "}" with ⌘, the way Terminal
            // does: a menu matches by character, and "[" with ⇧⌘ never sees
            // the "}" the keyboard sends (see `TabKeysTests`).
            Button("Show Previous Tab") { connectionStore.showTab(offset: -1) }
                .keyboardShortcut("{", modifiers: .command)
                .disabled(focusedTabCount < 2 || formIsOpen)
            Button("Show Next Tab") { connectionStore.showTab(offset: 1) }
                .keyboardShortcut("}", modifiers: .command)
                .disabled(focusedTabCount < 2 || formIsOpen)
        }
        if DevelopmentLaunch.isActive {
            CommandMenu("Debug") {
                Button("Load Sample Data") { sessionStore.loadSample() }
                    .disabled(formIsOpen)
                // The Docker lab in TestLab/: real servers to connect to.
                Button("Add Test Lab Sessions") { sessionStore.addTestLab() }
                    .disabled(formIsOpen)
                Button("Clear All Sessions") { sessionStore.clearAll() }
                    .disabled(formIsOpen)
            }
        }
    }

    private func connectSelected() {
        guard let id = sessionStore.selectedID else { return }
        connectionStore.connect(sessionID: id, in: sessionStore)
    }

    private func zoom(by delta: Int) {
        guard let connection = connectionStore.active else { return }
        if let desktop = connection.desktop { return desktop.zoom(by: delta) }
        if let desktop = connection.vnc { return desktop.zoom(by: delta) }
        guard connection.kind.hasTerminal else { return }
        connection.fontSize = themeStore.zoomedSize(from: connection.fontSize, by: delta)
    }

    /// False at either end of the range, so the menu shows there is no further to go.
    private func canZoom(by delta: Int) -> Bool {
        guard let connection = connectionStore.active, !formIsOpen else { return false }
        if let desktop = connection.desktop { return desktop.zoomed(by: delta) != nil }
        if let desktop = connection.vnc { return desktop.zoomed(by: delta) != nil }
        guard connection.kind.hasTerminal else { return false }
        let size = connection.fontSize ?? themeStore.terminalFontSize
        return (themeStore.zoomedSize(from: connection.fontSize, by: delta) ?? themeStore.terminalFontSize) != size
    }
}

/// Fixed geometry lifted from the mockup.
enum Metrics {
    /// The standard macOS titlebar. The mockup drew a 50pt bar carrying the
    /// quick-connect field and two buttons; the field is gone, the gear is a
    /// titlebar accessory, and what is left belongs in a titlebar of the usual
    /// height. `TrafficLightCentering` stops nudging the window buttons here.
    static let toolbarHeight: CGFloat = 28
    /// Including the 34pt tab rail on its left edge (`SidebarTabRail`).
    static let sidebarWidth: CGFloat = 282
    static let minimumPaneWidth: CGFloat = 240

    static func minimumWorkspaceWidth(columns: Int) -> CGFloat {
        CGFloat(columns) * minimumPaneWidth + CGFloat(columns - 1)
    }

    static func sidebarWidthRange(windowWidth: CGFloat, workspaceMinimum: CGFloat) -> ClosedRange<Double> {
        // The narrowest sidebar still fits the file toolbar's seven buttons.
        let minimum = 230.0
        return minimum...max(minimum, Double(windowWidth - workspaceMinimum))
    }
    static let tabBarHeight: CGFloat = 38
    /// The longest a tab's title gets before it is shortened in the middle,
    /// where a host name and a port both stay readable.
    static let tabTitleMaxWidth: CGFloat = 180
    static let statusBarHeight: CGFloat = 26
    static let defaultWindowSize = CGSize(width: 1280, height: 800)
    // Wide enough for the window controls and the welcome screen.
    static let minWindowSize = CGSize(width: 960, height: 560)
}

/// Asks before quitting ends live ssh sessions. AppKit's quit path, since
/// SwiftUI has no hook of its own that can cancel termination.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var connectionStore: ConnectionStore?
    weak var themeStore: ThemeStore?
    weak var appState: AppState?
    var tabMemoryKey: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        KubernetesClient.cleanOrphanedWorkspaces()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                let handled = MainActor.assumeIsolated {
                    Self.traceEscape(event)
                    guard event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                          let window = event.window, window.isMainWindow, window.isKeyWindow,
                          !(window is FormWindow),
                          NSApp.modalWindow == nil, window.attachedSheet == nil,
                          self?.appState?.isModalOpen != true,
                          let browser = self?.connectionStore?.active?.kubernetes else { return false }
                    return browser.dismissTopPanel()
                }
                if handled { return nil }
            }
            return Self.plusForEquals(event) ?? event
        }
    }

    /// Where Escape is headed, for the modal log: which window has the
    /// keyboard and what inside it will see the key first.
    private static func traceEscape(_ event: NSEvent) {
        let responder = NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        modalLog.debug("escape: key window \(NSApp.keyWindow?.title ?? "none", privacy: .public), responder \(responder, privacy: .public), modal \(NSApp.modalWindow?.title ?? "none", privacy: .public), event window \(event.window?.title ?? "none", privacy: .public)")
    }

    /// ⌘= as ⌘+. "Bigger" is ⌘+, which takes Shift on most layouts, and AppKit
    /// matches a menu's key equivalent by character, so ⌘= alone — the key
    /// people press to zoom — matched nothing. Rewritten, it reaches the menu
    /// item, which still decides whether it is enabled.
    nonisolated static func plusForEquals(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers == "=" else { return nil }
        return NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow,
                                modifierFlags: event.modifierFlags.union(.shift),
                                timestamp: event.timestamp, windowNumber: event.windowNumber,
                                context: nil, characters: "+", charactersIgnoringModifiers: "+",
                                isARepeat: event.isARepeat, keyCode: event.keyCode)
    }

    /// Written on the way out, quit or update alike, so the list is the one the
    /// user last saw. With the option off nothing is kept, and turning it on
    /// later does not bring back an old set of tabs. Info.plist must not
    /// declare sudden or automatic termination: with them the app was ended
    /// straight after `applicationShouldTerminate`, and this never ran.
    func applicationWillTerminate(_ notification: Notification) {
        FileBrowser.cleanClipboardFiles()
        // Keep the shell markers until TabMemory has excluded container shells.
        var kubernetesTabs = [Connection]()
        for tab in connectionStore?.allTabs ?? [] {
            if tab.kubernetes != nil || tab.kubernetesShell != nil { kubernetesTabs.append(tab) }
            else { tab.stopFileBrowser() }
        }
        defer {
            for tab in kubernetesTabs { tab.close() }
            // Only an application-wide quit should also close in-flight imports
            // and validations that have no tab yet.
            if notification.object is NSApplication { KubernetesClient.shutdown() }
        }
        guard let tabMemoryKey, let connectionStore, let themeStore else { return }
        if themeStore.reopenTabsAtLaunch {
            var memory = TabMemory(connectionStore)
            if let appState {
                let defaults = UserDefaults.standard
                memory.workspaceAppearance = .init(
                    sidebarWidth: defaults.object(forKey: "sidebar.width") as? Double ?? Double(Metrics.sidebarWidth),
                    sidebarHidden: appState.isSidebarHidden,
                    sidebarSide: themeStore.sidebarSide.rawValue,
                    sidebarTab: appState.sidebarTab.rawValue,
                    columns: defaults.object(forKey: "panes.columns") as? Double ?? 0.5,
                    rows: defaults.object(forKey: "panes.rows") as? Double ?? 0.5,
                    localDirectory: appState.localFiles.displayedPath)
            }
            memory.save(to: .standard, key: tabMemoryKey)
        } else {
            UserDefaults.standard.removeObject(forKey: tabMemoryKey)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let connectionStore, !connectionStore.canCloseTabs(connectionStore.allTabs) { return .terminateCancel }
        guard let connectionStore, let themeStore, themeStore.confirmClosingConnection else {
            return .terminateNow
        }
        let live = connectionStore.liveCount
        guard live > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Termstead?"
        alert.informativeText = live == 1
            ? "A connection is still open. Quitting ends its ssh session."
            : "\(live) connections are still open. Quitting ends their ssh sessions."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}
