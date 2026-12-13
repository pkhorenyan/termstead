import Foundation
import Testing
@testable import Termstead

@MainActor
struct TabMemoryTests {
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

    @Test func reconnectPreservesDuplicateTabsAndPaneFocus() {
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
        #expect(tabs.reconnectableTabs(for: "local").count == 2)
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
    @Test func aRemoteDesktopTabIsReopened() {
        let sessions = SessionStore.sample()
        let memory = TabMemory(tabs: [.init(sessionID: "nas"), .init(sessionID: "lab-rdp")], active: 1)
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
