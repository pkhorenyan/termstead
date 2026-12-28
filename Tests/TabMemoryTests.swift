import Foundation
import Testing
@testable import Termstead

@MainActor
struct TabMemoryTests {
    private let appearance = ConnectionStore.WorkspaceLayout(sidebarWidth: 300, sidebarHidden: false,
        sidebarSide: "left", sidebarTab: "sessions", columns: 0.6, rows: 0.5)

    @Test func switchingWorkspacesRetainsLiveTabsAndResetsBroadcast() {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        let tabs = store([("first", ""), ("second", "")])
        defer { tabs.closeAll() }
        tabs.setLayout(.sideBySide)
        tabs.saveWorkspace(name: "Production", appearance: appearance)
        let id = tabs.workspaceID
        let first = tabs.connections.first
        tabs.toggleBroadcast()
        _ = tabs.switchWorkspace(nil, appearance: appearance, sessions: sessions)
        #expect(tabs.connections.isEmpty)
        #expect(!tabs.isBroadcasting)
        #expect(tabs.allTabs.count == 2)
        _ = tabs.switchWorkspace(id, appearance: appearance, sessions: sessions)
        #expect(tabs.connections.first === first)
        #expect(tabs.layout == .sideBySide)
        #expect(!tabs.isBroadcasting)
    }

    @Test func emptyNamedWorkspaceRetainsIdentityAndCurrentAppearance() throws {
        let suite = "workspace-restore-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tabs = ConnectionStore()
        tabs.saveWorkspace(name: "Empty", appearance: appearance)
        var changed = appearance
        changed.localDirectory = "/tmp"
        changed.sidebarHidden = true
        changed.sidebarTab = "files"
        changed.columns = 0.7
        var memory = TabMemory(tabs)
        memory.workspaceAppearance = changed
        memory.save(to: defaults)
        let saved = try #require(TabMemory.load(from: defaults))
        #expect(saved.workspaceID == tabs.workspaceID)
        #expect(saved.workspaceAppearance == changed)
        #expect(saved.tabs.isEmpty)
    }

    @Test func findingBackgroundTransferReturnsToItsLiveWorkspace() throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        let tabs = store([("remote", "")])
        defer { tabs.closeAll() }
        let remote = try #require(tabs.active)
        var original = appearance
        original.localDirectory = "/tmp"
        tabs.saveWorkspace(name: "Files", appearance: original)
        let id = try #require(tabs.workspaceID)
        _ = tabs.switchWorkspace(nil, appearance: original, sessions: sessions)
        remote.hasFileConflict = true
        #expect(tabs.fileConflictTabs.map(\.id) == [remote.id])
        #expect(tabs.workspaceLabel(for: remote.id) == "Files")
        #expect(tabs.switchToWorkspace(containing: remote.id, appearance: appearance, sessions: sessions) == original)
        #expect(tabs.workspaceID == id)
        #expect(tabs.active === remote)
        remote.hasFileConflict = false
        #expect(tabs.fileConflictTabs.isEmpty)
    }

    @Test func restoredTabsKeepWorkspaceSidebarOnLogin() async throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        let memory = TabMemory(tabs: [.init(local: true)], active: 0)
        memory.reopen(in: tabs, sessions: sessions, preservesSidebar: true)
        let tab = try #require(tabs.active)
        #expect(tab.preservesSidebarOnLogin)
        let suite = "sidebar-restore-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.isSidebarHidden = true
        await state.showFiles(afterLoginOf: tab, in: tabs)
        #expect(state.isSidebarHidden)
        #expect(state.sidebarTab == .sessions)
    }

    @Test func deletingTheActiveWorkspaceNeverBroadcastsToDefault() throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        let tabs = store([("stage", "")])
        defer { tabs.closeAll() }
        tabs.setLayout(.grid)
        let source = try #require(tabs.active(in: 0))
        tabs.focus(pane: 1)
        tabs.add(Connection(sessionID: "stage2", title: "stage2", address: "", keyDescription: ""))
        tabs.focus(pane: 0)
        tabs.saveWorkspace(name: "Staging", appearance: appearance)
        let id = try #require(tabs.workspaceID)
        _ = tabs.switchWorkspace(nil, appearance: appearance, sessions: sessions)
        tabs.setLayout(.grid)
        tabs.focus(pane: 2)
        let prod = Connection(sessionID: "prod", title: "prod", address: "", keyDescription: "")
        tabs.add(prod)
        _ = tabs.switchWorkspace(id, appearance: appearance, sessions: sessions)
        tabs.toggleBroadcast()
        try #require(tabs.broadcastTargets(from: source).map(\.title) == ["stage2"])
        tabs.deleteWorkspace(id)
        #expect(tabs.active(in: 2) === prod)
        #expect(!tabs.isBroadcasting)
        #expect(tabs.broadcastTargets(from: source).isEmpty)
    }

    @Test func workspaceFollowsRenamesButNeverReusesADeletedSessionsName() throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        let web = Session(id: "web", user: "one", host: "127.0.0.1", port: 1, icon: .server)
        sessions.createSession(web, parentID: nil)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        tabs.connect(sessionID: "web", in: sessions)
        tabs.saveWorkspace(name: "Staging", appearance: appearance)
        let memory = try #require(tabs.workspaces.first?.memory)
        let identity = try #require(memory.tabs.first?.sessionIdentity)
        #expect(identity == sessions.session("web")?.persistentID)
        try #require(sessions.renameSession("web", to: "api"))
        #expect(memory.reopenable(in: sessions).tabs.first?.sessionID == "api")
        _ = sessions.delete([.init(kind: .session, id: "api")])
        sessions.createSession(web, parentID: nil)
        let replacement = try #require(sessions.session("web"))
        #expect(replacement.persistentID != identity)
        #expect(memory.reopenable(in: sessions).tabs.isEmpty)
        #expect(tabs.liveTab(for: replacement) == nil)
        #expect(tabs.reconnectableTabs(for: replacement).isEmpty)
    }

    @Test func legacyWorkspaceIsBoundOnceAndSurvivesSampleRelaunch() throws {
        let key = "workspace-test-\(UUID())"
        let defaultsKey = key + ".workspaces"
        defer { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        let legacy = ConnectionStore.Workspace(name: "Lab",
            memory: TabMemory(tabs: [.init(sessionID: "lab-direct")], active: 0), appearance: appearance)
        UserDefaults.standard.set(try JSONEncoder().encode([legacy]), forKey: defaultsKey)
        let tabs = ConnectionStore()
        tabs.loadWorkspaces(key: key, sessions: .sample())
        let initial = try #require(tabs.workspaces.first?.memory.tabs.first?.sessionIdentity)
        let next = SessionStore.sample()
        #expect(next.session("lab-direct")?.persistentID == initial)
        _ = next.delete([.init(kind: .session, id: "lab-direct")])
        next.createSession(Session(id: "lab-direct", user: "new", host: "127.0.0.1", port: 1, icon: .server),
                           parentID: nil)
        let reopened = ConnectionStore()
        reopened.loadWorkspaces(key: key, sessions: next)
        let saved = try #require(reopened.workspaces.first?.memory)
        #expect(saved.tabs.first?.sessionIdentity == initial)
        #expect(saved.reopenable(in: next).tabs.isEmpty)
    }

    @Test func x11ModesStayWithTheirTabsWithoutChangingTheSavedSession() throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        var db = Session(id: "db", user: "u", host: "127.0.0.1", port: 1, icon: .server, keyPath: "")
        db.x11Forwarding = .trusted
        sessions.createSession(db, parentID: nil)
        let saved = try #require(sessions.session(db.id))
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        tabs.connectWithX11(sessionID: db.id, in: sessions, mode: .off)
        tabs.connectWithX11(sessionID: db.id, in: sessions, mode: .inherit)
        #expect(tabs.connections.isEmpty)
        tabs.connect(sessionID: db.id, in: sessions)
        let ordinary = try #require(tabs.active)
        tabs.connectWithX11(sessionID: db.id, in: sessions)
        let x11 = try #require(tabs.active)
        tabs.connectWithX11(sessionID: db.id, in: sessions, mode: .trusted)
        let trusted = try #require(tabs.active)
        #expect(x11 !== ordinary)
        #expect(x11.belongs(to: saved))
        #expect(x11.plan?.x11Forwarding == .on)
        #expect(trusted.plan?.x11Forwarding == .trusted)
        #expect(ordinary.plan?.x11Forwarding == .trusted)
        #expect(sessions.session(db.id) == saved)

        db.agentForwarding = .on
        db.x11Forwarding = .off
        sessions.applySessionEdits(originalID: db.id, updated: db, parentID: nil)
        tabs.refreshSSHForwarding(sessionID: db.id, in: sessions)
        #expect(x11.plan?.agentForwarding == .on)
        #expect(x11.plan?.x11Forwarding == .on)
        #expect(trusted.plan?.x11Forwarding == .trusted)
        #expect(ordinary.plan?.x11Forwarding == .off)
        tabs.reconnect(sessionID: db.id, in: sessions)
        #expect(tabs.connections.map { $0.plan?.x11Forwarding } == [.off, .on, .trusted])
        db.jumps = [JumpHost(host: "127.0.0.1", port: 2)]
        sessions.applySessionEdits(originalID: db.id, updated: db, parentID: nil)
        tabs.refreshSSHForwarding(sessionID: db.id, in: sessions)
        #expect(tabs.connections.allSatisfy { $0.plan?.x11Forwarding == .off })
    }

    @Test(arguments: [SSHX11Forwarding.on, .trusted])
    func x11FollowsVaultRetriesButNeverTransfersToAnotherTargetOrSFTP(mode: SSHX11Forwarding) throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        var db = Session(id: "db", user: "u", host: "127.0.0.1", port: 1, icon: .server, auth: .password)
        db.vault = VaultReference(path: "secret/test", profileID: UUID())
        db.x11Forwarding = .off
        sessions.createSession(db, parentID: nil)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        tabs.connectWithX11(sessionID: db.id, in: sessions, mode: mode)
        let x11 = try #require(tabs.active)
        #expect(x11.plan?.target.vault == db.vault)
        x11.fail("Disconnected")
        x11.restart()
        #expect(x11.plan?.x11Forwarding == mode)
        db.port = 2
        sessions.applySessionEdits(originalID: db.id, updated: db, parentID: nil)
        tabs.reconnect(sessionID: db.id, in: sessions)
        #expect(tabs.active?.plan?.target.port == 2)
        #expect(tabs.active?.plan?.x11Forwarding == .off)

        db.kind = .sftp
        sessions.applySessionEdits(originalID: db.id, updated: db, parentID: nil)
        tabs.connectWithX11(sessionID: db.id, in: sessions, mode: mode)
        #expect(tabs.connections.count == 1)
    }

    @Test func savingSSHForwardingUpdatesTheNextReconnectInAllWorkspaces() throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        var db = Session(id: "db", user: "u", host: "127.0.0.1", port: 1, icon: .server, keyPath: "")
        db.agentForwarding = .on
        db.x11Forwarding = .trusted
        sessions.createSession(db, parentID: nil)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        tabs.connect(sessionID: db.id, in: sessions)
        let parked = try #require(tabs.active)
        tabs.saveWorkspace(name: "Database", appearance: appearance)
        _ = tabs.switchWorkspace(nil, appearance: appearance, sessions: sessions)
        tabs.connect(sessionID: db.id, in: sessions, newTab: true)
        let active = try #require(tabs.active)
        db.agentForwarding = .off
        db.x11Forwarding = .off
        sessions.applySessionEdits(originalID: db.id, updated: db, parentID: nil)
        tabs.refreshSSHForwarding(sessionID: db.id, in: sessions)
        #expect(tabs.active === active)
        for tab in [parked, active] {
            #expect(tab.plan?.agentForwarding == .off)
            #expect(tab.plan?.x11Forwarding == .off)
        }
        db.agentForwarding = .on
        db.x11Forwarding = .on
        sessions.applySessionEdits(originalID: db.id, updated: db, parentID: nil)
        tabs.refreshSSHForwarding(sessionID: db.id, in: sessions)
        #expect(parked.plan?.agentForwarding == .on)
        #expect(active.plan?.x11Forwarding == .on)
        db.host = "new.example"
        sessions.applySessionEdits(originalID: db.id, updated: db, parentID: nil)
        tabs.refreshSSHForwarding(sessionID: db.id, in: sessions)
        #expect(active.plan?.target.host == "127.0.0.1")
        #expect(active.plan?.agentForwarding == .off)
        #expect(active.plan?.x11Forwarding == .off)
    }

    @Test func reconnectReplacesParkedTabsInPlaceWithoutStealingFocus() throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        sessions.createSession(Session(id: "db", user: "u", host: "127.0.0.1", port: 1, icon: .server),
                               parentID: nil)
        let db = try #require(sessions.session("db"))
        let tabs = store([("other", "")])
        defer { tabs.closeAll() }
        tabs.setLayout(.sideBySide)
        tabs.focus(pane: 0)
        tabs.connect(sessionID: db.id, in: sessions)
        tabs.focus(pane: 1)
        tabs.connect(sessionID: db.id, in: sessions, newTab: true)
        let originals = Set(tabs.reconnectableTabs(for: db).map(\.id))
        tabs.saveWorkspace(name: "Database", appearance: appearance)
        let id = try #require(tabs.workspaceID)
        _ = tabs.switchWorkspace(nil, appearance: appearance, sessions: sessions)
        let current = Connection(sessionID: nil, title: "current", address: "", keyDescription: "")
        tabs.add(current)
        #expect(tabs.reconnectableTabs(for: db).count == 2)
        tabs.reconnect(sessionID: db.id, in: sessions)
        #expect(tabs.active === current)
        #expect(tabs.connections.count == 1)
        #expect(tabs.allTabs.count == 4)
        #expect(originals.isDisjoint(with: tabs.allTabs.map(\.id)))
        _ = tabs.switchWorkspace(id, appearance: appearance, sessions: sessions)
        #expect(tabs.focusedPane == 1)
        #expect(tabs.active(in: 0)?.sessionID == "db")
        #expect(tabs.active(in: 1)?.sessionID == "db")
        #expect(tabs.activeID == tabs.active?.id)
    }

    @Test func sampleTabsUseTheirOwnSnapshotAndRestoreFocusInAnEmptyPane() throws {
        let suite = "termstead-tab-memory-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let real = TabMemory(tabs: [.init(sessionID: "saved")], active: 0)
        real.save(to: defaults)
        defaults.set(true, forKey: "sb-sample")
        let sample = SessionStorage.forThisLaunch(defaults: defaults, environment: [:])
        let key = try #require(sample.tabMemoryKey)
        #expect(key == TabMemory.sampleKey)

        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        sessions.createSession(Session(id: "test", user: "u", host: "127.0.0.1", port: 1, icon: .server), parentID: nil)
        let tabs = store([("test", "")])
        tabs.setLayout(.sideBySide)
        tabs.focus(pane: 1)
        TabMemory(tabs).save(to: defaults, key: key)
        let restored = ConnectionStore()
        defer { restored.closeAll() }
        try #require(TabMemory.load(from: defaults, key: key)).reopen(in: restored, sessions: sessions)
        #expect(restored.layout == .sideBySide)
        #expect(restored.tabs(in: 0).first?.sessionID == "test")
        #expect(restored.focusedPane == 1)
        #expect(restored.active == nil)
        #expect(TabMemory.load(from: defaults) == real)

        defaults.set("appearance", forKey: "sb-route")
        #expect(SessionStorage.forThisLaunch(defaults: defaults, environment: [:]).tabMemoryKey == nil)
        #expect(SessionStorage.forThisLaunch(defaults: defaults,
            environment: ["XCTestBundlePath": "/tests"]).tabMemoryKey == nil)
    }

    private func store(_ tabs: [(session: String?, address: String)]) -> ConnectionStore {
        let store = ConnectionStore()
        for tab in tabs {
            store.add(Connection(sessionID: tab.session, title: tab.session ?? tab.address,
                                 address: tab.address, keyDescription: ""))
        }
        return store
    }

    @Test func remembersEachTabInOrderWithTheOneInFront() {
        let tabs = store([("prod-web-01", "deploy@10.0.1.12:22"), (nil, "me@example.org:2222"),
                          ("prod-web-01", "deploy@10.0.1.12:22")])
        tabs.activeID = tabs.connections[1].id
        let memory = TabMemory(tabs)
        #expect(memory.tabs == [TabMemory.Tab(sessionID: "prod-web-01"),
                                TabMemory.Tab(address: "me@example.org:2222"),
                                TabMemory.Tab(sessionID: "prod-web-01")])
        #expect(memory.active == 1)
    }

    /// A tunnel connection shown as a tab (it needed a password) is not a
    /// shell, and must not come back as one at the next launch.
    @Test func aTunnelConnectionIsNotRemembered() {
        let tabs = store([("prod-web-01", "deploy@10.0.1.12:22")])
        tabs.add(Connection(sessionID: "prod-web-01", title: "prod-web-01 — 8080 → localhost:80",
                            address: "deploy@10.0.1.12:22", keyDescription: "", isTunnelOnly: true))
        let memory = TabMemory(tabs)
        #expect(memory.tabs == [TabMemory.Tab(sessionID: "prod-web-01")])
        #expect(memory.active == nil, "the tunnel tab was in front, and is not remembered")
    }

    /// "Save & reconnect" in Session settings reconnects the terminal; a
    /// tunnel connection shown as a tab is port forwarding's, and stays.
    @Test func reconnectingLeavesATunnelConnectionAlone() {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        // Refused at once, so the reconnected tab ends without waiting on anything.
        let refused = Session(id: "local", user: "u", host: "127.0.0.1", port: 1, icon: .server)
        sessions.createSession(refused, parentID: nil)
        let tabs = ConnectionStore()
        let terminal = Connection(sessionID: "local", title: "local", address: "", keyDescription: "")
        let tunnel = Connection(sessionID: "local", title: "local — 8080 → localhost:80", address: "",
                                keyDescription: "", isTunnelOnly: true)
        tabs.add(terminal)
        tabs.add(tunnel)
        tabs.reconnect(sessionID: "local", in: sessions)
        defer { tabs.closeAll() }
        #expect(tabs.connections.contains { $0 === tunnel }, "the tunnel connection was closed")
        #expect(!tabs.connections.contains { $0 === terminal })
        #expect(tabs.connections.filter { !$0.isTunnelOnly }.count == 1)
    }

    @Test func reconnectPreservesDuplicateTabsAndPaneFocus() throws {
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        sessions.createSession(Session(id: "local", user: "u", host: "127.0.0.1", port: 1, icon: .server), parentID: nil)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        tabs.setLayout(.sideBySide)
        let first = Connection(sessionID: "local", title: "local", address: "", keyDescription: "")
        let other = Connection(sessionID: nil, title: "Other", address: "", keyDescription: "")
        let second = Connection(sessionID: "local", title: "local", address: "", keyDescription: "")
        tabs.focus(pane: 0)
        tabs.add(first)
        tabs.add(other)
        tabs.focus(pane: 1)
        tabs.add(second)
        tabs.focus(pane: 0)
        tabs.reconnect(sessionID: "local", in: sessions)
        #expect(tabs.tabs(in: 0).first?.sessionID == "local")
        #expect(tabs.tabs(in: 0).last === other)
        #expect(tabs.tabs(in: 1).first?.sessionID == "local")
        let session = try #require(sessions.session("local"))
        #expect(tabs.reconnectableTabs(for: session).count == 2)
        #expect(tabs.active === other)
        #expect(tabs.focusedPane == 0)
        #expect(!tabs.connections.contains { $0 === first || $0 === second })
    }

    /// With sudden or automatic termination declared, quitting ended the app
    /// right after `applicationShouldTerminate`: `applicationWillTerminate`,
    /// which saves the tabs, never ran, and nothing was reopened.
    @Test func theAppIsNotKilledWithoutBeingToldItIsQuitting() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSSupportsSuddenTermination") == nil)
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSSupportsAutomaticTermination") == nil)
    }

    @Test func survivesARoundTripAndForgetsAnEmptyStrip() throws {
        let suite = "termstead-tabs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let memory = TabMemory(tabs: [.init(sessionID: "nas"), .init(address: "pi@raspberry")], active: 1)
        memory.save(to: defaults)
        #expect(TabMemory.load(from: defaults) == memory)

        TabMemory(tabs: [], active: nil).save(to: defaults)
        #expect(TabMemory.load(from: defaults) == nil)
    }

    @Test func skipsSessionsDeletedSinceAndKeepsTheFrontTab() {
        let sessions = SessionStore.sample()
        let memory = TabMemory(tabs: [.init(sessionID: "gone"), .init(sessionID: "nas"),
                                      .init(address: ""), .init(sessionID: "db-primary")],
                               active: 3)
        let plan = memory.reopenable(in: sessions)
        #expect(plan.tabs == [.init(sessionID: "nas"), .init(sessionID: "db-primary")])
        #expect(plan.active == 1)

        // The front tab itself gone: nothing in particular comes to the front.
        let lost = TabMemory(tabs: [.init(sessionID: "nas"), .init(sessionID: "gone")], active: 1)
        #expect(lost.reopenable(in: sessions).active == nil)
    }

    /// A remote desktop's tab comes back as one, and starts connecting.
    @Test func aRemoteDesktopTabIsReopened() throws {
        let sessions = SessionStore.sample()
        // Avoid asking Keychain for the user's saved lab password in the test host.
        let name = "rdp-test-\(UUID())"
        try #require(sessions.renameSession("lab-rdp", to: name))
        let memory = TabMemory(tabs: [.init(sessionID: "nas"), .init(sessionID: name)], active: 1)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        memory.reopen(in: tabs, sessions: sessions)
        let desktop = tabs.connections.last
        #expect(desktop?.kind == .rdp)
        #expect(desktop?.desktop?.phase == .connecting)
        #expect(tabs.active === desktop)
    }

    @Test func closingSeveralTabsAsksOnceWhileAnyIsLive() {
        let tabs = store([(nil, "a"), (nil, "b"), (nil, "c")])
        let ids = tabs.connections.prefix(2).map(\.id)
        let state = AppState()

        // A tab that was never started counts as live, as one still connecting does.
        state.requestClose(Array(ids), in: tabs, confirm: true)
        #expect(state.pendingCloseGroup == Array(ids))
        #expect(tabs.connections.count == 3)

        state.pendingCloseGroup = nil
        state.requestClose(Array(ids), in: tabs, confirm: false)
        #expect(state.pendingCloseGroup == nil)
        #expect(tabs.connections.map(\.title) == ["c"])
    }
}
