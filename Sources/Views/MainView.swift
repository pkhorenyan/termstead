import SwiftUI

struct MainView: View {
    @Environment(\.theme) private var theme
    @Environment(\.openWindow) private var openWindow
    @Environment(ThemeStore.self) private var themeStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(SnippetStore.self) private var snippetStore
    @Environment(AppState.self) private var appState
    @Environment(SessionStorage.self) private var storage
    @Environment(ConnectionStore.self) private var connectionStore

    /// All tabs share the same preferred width, remembered between launches.
    @AppStorage("sidebar.width") private var sidebarWidth: Double = Double(Metrics.sidebarWidth)

    @AppStorage("panes.columns") private var workspaceColumns = 0.5
    @AppStorage("panes.rows") private var workspaceRows = 0.5

    private var workspaceAppearance: ConnectionStore.WorkspaceLayout {
        .init(sidebarWidth: sidebarWidth, sidebarHidden: appState.isSidebarHidden,
              sidebarSide: sidebarSide.rawValue, sidebarTab: appState.sidebarTab.rawValue,
              columns: workspaceColumns, rows: workspaceRows, localDirectory: appState.localFiles.displayedPath)
    }

    private func selectWorkspace(_ id: UUID?) {
        guard let appearance = connectionStore.switchWorkspace(id, appearance: workspaceAppearance,
                                                               sessions: sessionStore) else { return }
        applyWorkspaceAppearance(appearance)
    }

    private func applyWorkspaceAppearance(_ appearance: ConnectionStore.WorkspaceLayout) {
        for connection in connectionStore.connections {
            connection.preservesSidebarOnLogin = true
        }
        sidebarWidth = appearance.sidebarWidth
        appState.isSidebarHidden = appearance.sidebarHidden
        themeStore.sidebarSide = ThemeStore.SidebarSide(rawValue: appearance.sidebarSide) ?? .left
        appState.sidebarTab = AppState.SidebarTab(rawValue: appearance.sidebarTab) ?? .sessions
        workspaceColumns = appearance.columns
        workspaceRows = appearance.rows
        appState.localFiles.restoreLocalDirectory(appearance.localDirectory)
    }

    private func showTransfer(_ id: UUID) {
        guard connectionStore.allTabs.contains(where: { $0.id == id }) else { return }
        if let appearance = connectionStore.switchToWorkspace(containing: id, appearance: workspaceAppearance,
                                                               sessions: sessionStore) {
            applyWorkspaceAppearance(appearance)
        }
        connectionStore.presentsDesktop = false
        connectionStore.activeID = id
        appState.showLocalFiles()
    }

    private func promptWorkspace(existing: ConnectionStore.Workspace? = nil) {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Save Current Workspace" : "Rename Workspace"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: existing?.name ?? "")
        field.placeholderString = "Workspace name"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard let window = NSApp.keyWindow, window.attachedSheet == nil else { return }
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            if let existing { connectionStore.renameWorkspace(existing.id, name: name) }
            else { connectionStore.saveWorkspace(name: name, appearance: workspaceAppearance) }
        }
    }

    private func deleteWorkspace(_ workspace: ConnectionStore.Workspace) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(workspace.name)”?"
        alert.informativeText = "Any connections kept in the background for this workspace will close."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete")
        guard let window = NSApp.keyWindow else { return }
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { connectionStore.deleteWorkspace(workspace.id) }
        }
    }

    private var workspaceMenu: TitlebarWorkspaceMenu? {
        guard !connectionStore.workspaces.isEmpty else { return nil }
        return TitlebarWorkspaceMenu(theme: theme, workspaces: connectionStore.workspaces,
                              activeID: connectionStore.workspaceID,
                              conflicts: connectionStore.fileConflictTabs.map {
                                  .init(id: $0.id, label: "\(connectionStore.workspaceLabel(for: $0.id)) / \($0.title)")
                              },
                              showTransfer: showTransfer, select: selectWorkspace,
                              save: { promptWorkspace() },
                              update: { connectionStore.updateWorkspace(appearance: workspaceAppearance) },
                              rename: { promptWorkspace(existing: $0) }, delete: deleteWorkspace)
    }

    private var showsWelcome: Bool { connectionStore.connections.isEmpty && connectionStore.layout == .single }

    private var sidebarSide: ThemeStore.SidebarSide {
        themeStore.sidebarSide
    }

    /// The sidebar, on whichever side Settings puts it. Its divider and the
    /// grab strip that resizes it sit on the edge facing the terminal.
    private func sidebar(windowWidth: CGFloat) -> some View {
        let side = sidebarSide
        let inner: Alignment = side == .left ? .trailing : .leading
        let workspaceMinimum = showsWelcome ? EmptyStateView.contentWidth
            : Metrics.minimumWorkspaceWidth(columns: connectionStore.layout.columns)
        let range = Metrics.sidebarWidthRange(windowWidth: windowWidth,
                                              workspaceMinimum: workspaceMinimum)
        let width = Binding(
            get: { min(range.upperBound, max(range.lowerBound, sidebarWidth)) },
            set: { sidebarWidth = $0 }
        )
        return SidebarView(side: side)
            .frame(width: CGFloat(width.wrappedValue))
            .background(theme.sidebar.color)
            .overlay(alignment: inner) { Divider1(theme.border, vertical: true) }
            .overlay(alignment: inner) {
                SidebarResizeHandle(width: width,
                                    range: range,
                                    defaultWidth: Double(Metrics.sidebarWidth),
                                    growsLeftward: side == .right)
                    .frame(width: SidebarResizeHandle.grabWidth)
                    .resizeCursor()
                    .offset(x: (side == .left ? 1 : -1) * SidebarResizeHandle.grabWidth / 2)
            }
            .zIndex(1)
    }

    /// The welcome screen whenever no tab is open — saved hosts or not. Its
    /// quick-connect field is useful either way, and an empty tab strip over a
    /// blank terminal said nothing.
    @ViewBuilder
    private var mainColumn: some View {
        // Split, the panes show even when empty: each says how to fill it.
        if showsWelcome {
            EmptyStateView()
        } else {
            terminalColumn
        }
    }

    var body: some View {
        @Bindable var appState = appState

        VStack(spacing: 0) {
            GeometryReader { geometry in
                let showsSidebar = !appState.isSidebarHidden && !connectionStore.presentsDesktop
                HStack(spacing: 0) {
                    if showsSidebar && sidebarSide == .left { sidebar(windowWidth: geometry.size.width) }
                    mainColumn
                        .frame(maxWidth: .infinity)
                    if showsSidebar && sidebarSide == .right { sidebar(windowWidth: geometry.size.width) }
                }
                .frame(maxHeight: .infinity)
            }
            // Keeps every background in this row out of the titlebar. SwiftUI
            // backgrounds bleed up into the safe area, so the strip used to be
            // painted by whatever happened to be at the top of each column:
            // the sidebar's tone on the left, and on the right the tab bar's —
            // or, with no tabs, the terminal's near-black from the first-launch
            // screen, which split the titlebar in two. Clipped, the strip is
            // painted by the root background alone, one tone in every state.
            .clipped()
            // Closes off the titlebar. An overlay rather than a row in the
            // `VStack`: overlays are not offered the safe area, so this lands
            // exactly on the titlebar's lower edge.
            .overlay(alignment: .top) { Divider1(theme.border) }

            if !connectionStore.presentsDesktop {
                StatusBarView()
                    .frame(height: Metrics.statusBarHeight)
                    .background(theme.chrome.color)
                    .overlay(alignment: .top) { Divider1(theme.border) }
            }
        }
        // The safe-area inset is kept: the titlebar is a real one, and the
        // content belongs below it. This is the only background that reaches
        // the titlebar strip (see `.clipped()` above), so it sets the strip's
        // tone — the sidebar's, which the strip has always shown beside it.
        .background(theme.sidebar.color)
        .background(PaneSearchInput(onFind: { appState.openContextFind(in: connectionStore) }))
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            connectionStore.presentsDesktop = false
        }
        .onChange(of: appState.workspaceAction) { _, request in
            guard let request else { return }
            appState.workspaceAction = nil
            switch request {
            case .save:
                promptWorkspace()
            case .update:
                connectionStore.updateWorkspace(appearance: workspaceAppearance)
            case .select(let id):
                selectWorkspace(id)
            case .rename(let id):
                if let workspace = connectionStore.workspaces.first(where: { $0.id == id }) {
                    promptWorkspace(existing: workspace)
                }
            case .delete(let id):
                if let workspace = connectionStore.workspaces.first(where: { $0.id == id }) {
                    deleteWorkspace(workspace)
                }
            case .showTransfer(let id):
                showTransfer(id)
            }
        }
        .onChange(of: connectionStore.activeID) { _, _ in
            if connectionStore.active?.kind == .kubernetes {
                appState.sidebarTab = .files
                appState.isSidebarHidden = false
            }
            if connectionStore.presentsDesktop, connectionStore.active?.vnc == nil {
                connectionStore.presentsDesktop = false
                if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                }
            }
            if let connection = connectionStore.active, !connection.preservesSidebarOnLogin,
               connection.kind.isFileBrowser, connection.isLoggedIn {
                appState.showLocalFiles()
            }
        }
        .background(
            WindowConfigurator(theme: theme,
                               toolbarHeight: Metrics.toolbarHeight,
                               minSize: Metrics.minWindowSize,
                               titlebarTitle: "Termstead",
                               sidebarToggle: .init(isHidden: appState.isSidebarHidden,
                                                    side: sidebarSide,
                                                    toggle: { appState.isSidebarHidden.toggle() }),
                               workspaceMenu: workspaceMenu,
                               frameAutosaveName: "MainWindow",
                               onOpenAppearance: {
                                   openWindow(id: TermsteadApp.appearanceWindowID)
                               },
                               paneLayout: connectionStore.layout,
                               onPaneLayout: { connectionStore.setLayout($0) },
                               broadcasting: connectionStore.isBroadcasting && connectionStore.canBroadcast,
                               canBroadcast: connectionStore.canBroadcast,
                               onBroadcast: { connectionStore.toggleBroadcast() })
        )
        .alert(appState.importReport?.title ?? "",
               isPresented: Binding(get: { appState.importReport != nil },
                                    set: { if !$0 { appState.importReport = nil } })) {
            Button("OK", role: .cancel) { appState.importReport = nil }
        } message: {
            Text(appState.importReport?.detail ?? "")
        }
        .alert(closeTitle,
               isPresented: Binding(get: { appState.pendingClose != nil },
                                    set: { if !$0 { appState.pendingClose = nil } })) {
            Button("Close", role: .destructive) {
                if let id = appState.pendingClose { connectionStore.close(id) }
                appState.pendingClose = nil
            }
                // A destructive button is not the default by itself; Return should close.
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { appState.pendingClose = nil }
        } message: {
            Text("Its ssh session ends, and anything running in it that is not under tmux or nohup stops.")
        }
        .alert(groupCloseTitle,
               isPresented: Binding(get: { appState.pendingCloseGroup != nil },
                                    set: { if !$0 { appState.pendingCloseGroup = nil } })) {
            Button("Close", role: .destructive) {
                appState.pendingCloseGroup?.forEach(connectionStore.close)
                appState.pendingCloseGroup = nil
            }
                // A destructive button is not the default by itself; Return should close.
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { appState.pendingCloseGroup = nil }
        } message: {
            Text("Their ssh sessions end, and anything running in them that is not under tmux or nohup stops.")
        }
        .alert("Saved data could not be read",
               isPresented: Binding(get: { storage.loadProblem != nil || snippetStore.loadProblem != nil },
                                    set: {
                                        if !$0 { storage.loadProblem = nil; snippetStore.loadProblem = nil }
                                    })) {
            Button("OK") { storage.loadProblem = nil; snippetStore.loadProblem = nil }
        } message: {
            Text([storage.loadProblem, snippetStore.loadProblem].compactMap { $0 }.joined(separator: "\n\n"))
        }
        .alert("Changes could not be saved",
               isPresented: Binding(get: { storage.saveProblem != nil || snippetStore.saveProblem != nil },
                                    set: {
                                        if !$0 { storage.saveProblem = nil; snippetStore.saveProblem = nil }
                                    })) {
            Button("Retry") {
                // Let the alert finish dismissing before a failed retry can
                // present its error again.
                DispatchQueue.main.async { storage.retrySave(); snippetStore.retrySave() }
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text([storage.saveProblem, snippetStore.saveProblem].compactMap { $0 }.joined(separator: "\n\n")
                 + "\n\nThe changes are still in memory. Try saving again before quitting Termstead.")
        }
        // A hidden sidebar takes the keyboard with it when the tree or its
        // search field had it; the terminal in front gets it instead.
        .onChange(of: appState.isSidebarHidden) {
            guard appState.isSidebarHidden, let terminal = connectionStore.active?.terminalView,
                  let window = terminal.window else { return }
            window.makeFirstResponder(terminal)
        }
        .onChange(of: themeStore.showServerLoad, initial: true) {
            connectionStore.watchesServerLoad = themeStore.showServerLoad
        }
        .onChange(of: themeStore.logFolderPath, initial: true) {
            connectionStore.logFolder = themeStore.logFolder
        }
        .onChange(of: themeStore.reconnectAutomatically, initial: true) {
            connectionStore.reconnectsAutomatically = themeStore.reconnectAutomatically
        }
        .onAppear {
            connectionStore.onLogin = { [appState, themeStore, connectionStore] connection in
                Task {
                    await appState.showFiles(afterLoginOf: connection, in: connectionStore,
                                             opensFilesAfterLogin: themeStore.showFilesAfterLogin)
                }
            }
            if appState.applyLaunchRoute() == "appearance" {
                openWindow(id: TermsteadApp.appearanceWindowID)
            }
            if !appState.didReopenTabs {
                connectionStore.loadWorkspaces(key: storage.tabMemoryKey, sessions: sessionStore)
            }
            // Development hooks, like `-sb-route`: `-sb-connect a,b,c` opens
            // those sessions' tabs in order, the first one in front, and
            // `-sb-sidebar files` shows the Files tab, so both can be looked
            // at without clicking.
            let defaults = UserDefaults.standard
            // `-sb-layout sideBySide|stacked|grid` splits the window, and
            // `-sb-connect` then deals its tabs out to the panes in turn.
            if let raw = defaults.string(forKey: "sb-layout"), let layout = PaneLayout(rawValue: raw) {
                connectionStore.setLayout(layout)
            }
            if let names = defaults.string(forKey: "sb-connect") {
                let ids = names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                let panes = connectionStore.layout.paneCount
                for (index, id) in ids.enumerated() {
                    if panes > 1 { connectionStore.focus(pane: index % panes) }
                    connectionStore.connect(sessionID: id, in: sessionStore)
                }
                if let first = ids.first,
                   let tab = connectionStore.connections.first(where: { $0.sessionID == first }) {
                    connectionStore.activeID = tab.id
                }
            }
            // `-sb-tunnels a,b` starts those sessions' port forwarding.
            if let names = defaults.string(forKey: "sb-tunnels") {
                for id in names.split(separator: ",") {
                    connectionStore.startTunnels(sessionID: id.trimmingCharacters(in: .whitespaces), in: sessionStore)
                }
            }
            // `-sb-broadcast YES` turns broadcast input on over those panes.
            if defaults.bool(forKey: "sb-broadcast"), !connectionStore.isBroadcasting {
                connectionStore.toggleBroadcast()
            }
            if let tab = defaults.string(forKey: "sb-sidebar").flatMap(AppState.SidebarTab.init) {
                appState.sidebarTab = tab
            }
            // The tabs open at the last quit, once per launch and only into an
            // empty strip — the window can appear again later in the run.
            if let key = storage.tabMemoryKey, themeStore.reopenTabsAtLaunch, !appState.didReopenTabs,
               connectionStore.connections.isEmpty, let memory = TabMemory.load(from: defaults, key: key) {
                connectionStore.restoreWorkspaceIdentity(memory.workspaceID)
                let appearance = memory.workspaceAppearance
                    ?? connectionStore.workspaces.first(where: { $0.id == memory.workspaceID })?.appearance
                memory.reopen(in: connectionStore, sessions: sessionStore, preservesSidebar: appearance != nil)
                if let appearance {
                    applyWorkspaceAppearance(appearance)
                }
            }
            appState.didReopenTabs = true
            // `-sb-color-picker YES` opens the custom color dialog over the window.
            if defaults.bool(forKey: "sb-color-picker") {
                DispatchQueue.main.async {
                    ColorPickerWindow.present(start: RGB(0xE07BD8), over: NSApp.windows.first { $0.isVisible },
                                              theme: theme) { _ in }
                }
            }
        }
        // Not `.sheet`: a sheet is pinned to the parent window and cannot be
        // moved. The forms are windows of their own — see `FormWindowPresenter`.
        .background(
            FormWindowPresenter(route: $appState.route,
                                theme: theme,
                                themeStore: themeStore,
                                sessionStore: sessionStore,
                                connectionStore: connectionStore,
                                snippetStore: snippetStore)
        )
    }

    private var groupCloseTitle: String {
        let count = appState.pendingCloseGroup?.count ?? 0
        return count == 1 ? "Close 1 tab?" : "Close \(count) tabs?"
    }

    private var closeTitle: String {
        let title = connectionStore.connections.first { $0.id == appState.pendingClose }?.title
        return title.map { "Close the connection to \($0)?" } ?? "Close the connection?"
    }

    /// The panes, each with its own tabs (`PaneLayoutView`).
    private var terminalColumn: some View {
        PaneLayoutView()
            // A tab dragged off its strip follows the pointer, inside the
            // panes only: not over the sidebar or the status bar.
            .overlay { TabGhostLayer() }
            .onChange(of: Set(connectionStore.terminalSearchTargets.map(\.id))) { appState.clearFindResults() }
    }
}

/// A one-pixel separator that stays one pixel on Retina.
struct Divider1: View {
    private let color: RGB
    private let vertical: Bool

    init(_ color: RGB, vertical: Bool = false) {
        self.color = color
        self.vertical = vertical
    }

    var body: some View {
        Rectangle()
            .fill(color.color)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
