import AppKit
import Testing
@testable import Termstead

@MainActor
struct TerminalFindTests {
    private func terminal() -> (SSHTerminalView, NSPasteboard) {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("termstead-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        view.copyPasteboard = pasteboard
        view.copyOnSelect = true
        view.feed(text: "boot ok\r\nnginx: ERROR upstream timed out\r\ndisk ok\r\n")
        return (view, pasteboard)
    }

    private func settle() async throws {
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func findSelectsTheMatch() {
        let (view, pasteboard) = terminal()
        defer { pasteboard.releaseGlobally() }
        #expect(view.find("upstream", upward: true, caseSensitive: false))
        #expect(view.getSelection() == "upstream")
    }

    @Test func caseSensitivityIsHonoured() {
        let (view, pasteboard) = terminal()
        defer { pasteboard.releaseGlobally() }
        #expect(!view.find("error", upward: true, caseSensitive: true))
        #expect(view.find("error", upward: true, caseSensitive: false))
    }

    @Test func missingTermReportsNotFound() {
        let (view, pasteboard) = terminal()
        defer { pasteboard.releaseGlobally() }
        #expect(!view.find("kernel panic", upward: true, caseSensitive: false))
        #expect(!view.find("", upward: true, caseSensitive: false))
    }

    /// A match is a selection; copy-on-select must not put it on the clipboard.
    @Test func findingLeavesTheClipboardAlone() async throws {
        let (view, pasteboard) = terminal()
        defer { pasteboard.releaseGlobally() }
        view.find("upstream", upward: true, caseSensitive: false)
        view.find("ok", upward: true, caseSensitive: false)
        try await settle()
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func endFindClearsTheSelection() {
        let (view, pasteboard) = terminal()
        defer { pasteboard.releaseGlobally() }
        view.find("disk", upward: true, caseSensitive: false)
        view.endFind()
        #expect(!view.selectionActive)
    }

    @Test func appStateTracksStatusAndClearsTheOldTab() {
        let (first, firstBoard) = terminal()
        let (second, secondBoard) = terminal()
        defer { firstBoard.releaseGlobally(); secondBoard.releaseGlobally() }
        let state = AppState()
        state.findQuery = "nginx"
        state.find(in: [first], upward: true)
        #expect(state.findStatus == .found(1))
        #expect(first.selectionActive)

        state.find(in: [second], upward: true)
        #expect(!first.selectionActive)
        #expect(second.selectionActive)

        state.findQuery = "absent"
        state.find(in: [second], upward: true)
        #expect(state.findStatus == .notFound)

        state.closeFind()
        #expect(!state.isFindOpen)
        #expect(state.findStatus == .idle)
    }

    @Test func broadcastFindHighlightsMatchesAndClearsThemTogether() throws {
        let store = ConnectionStore()
        store.setLayout(.grid)
        for pane in 0..<4 {
            store.focus(pane: pane)
            let tab = Connection(sessionID: nil, title: "Test pane", address: "", keyDescription: "",
                                 kind: pane == 3 ? .sftp : .ssh)
            store.add(tab)
            tab.terminalView.feed(text: pane == 1 ? "disk ok\r\n" : "upstream timed out\r\n")
        }
        store.focus(pane: 0)
        store.toggleBroadcast()
        let tabs = store.connections
        let state = AppState()
        state.openFind()
        state.findQuery = "upstream"
        state.find(in: store.terminalSearchTargets.map(\.terminalView), upward: true)

        #expect(state.findStatus == .found(2))
        #expect(tabs[0].terminalView.getSelection() == "upstream")
        #expect(!tabs[1].terminalView.selectionActive)
        #expect(tabs[2].terminalView.getSelection() == "upstream")
        #expect(!tabs[3].terminalView.selectionActive)
        #expect(store.focusedPane == 0)

        store.toggleBroadcast(pane: 2)
        state.find(in: store.terminalSearchTargets.map(\.terminalView), upward: false)
        #expect(state.findStatus == .found(1))
        #expect(!tabs[2].terminalView.selectionActive)

        state.closeFind()
        #expect(state.findStatus == .idle)
        #expect(tabs.allSatisfy { !$0.terminalView.selectionActive })
    }

    @Test func scrollbackSizeIsApplied() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.scrollbackLines = 50_000
        #expect(view.scrollbackLines == 50_000)
        #expect(view.getTerminal().options.scrollback == 50_000)

        // Keeps more than SwiftTerm's default of 500 lines.
        view.scrollbackLines = 10_000
        for index in 0..<2_000 { view.feed(text: "line \(index)\r\n") }
        #expect(view.find("line 3", upward: false, caseSensitive: false))
        #expect(view.getSelection() == "line 3")
    }
}
