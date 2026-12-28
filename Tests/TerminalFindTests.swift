import AppKit
import SwiftUI
import Testing
@testable import SwiftTerm
@testable import Termstead

@MainActor
struct TerminalFindTests {
    @Test func findBarStaysCompactAndKeepsItsWidthWhenTheStatusAppears() {
        let connections = ConnectionStore()
        let first = Connection(sessionID: nil, title: "First", address: "", keyDescription: "")
        connections.add(first)
        func width(for status: AppState.FindStatus, query: String = "") -> CGFloat {
            let state = AppState()
            state.findQuery = query
            state.findStatus = status
            let view = FindBar(theme: .graphite, terminal: first.terminalView)
                .environment(state)
                .environment(connections)
            return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 900, height: 300)).width
        }
        let empty = width(for: .idle)
        #expect(empty <= 336)
        #expect(width(for: .notFound, query: String(repeating: "abc", count: 40)) == empty)
        #expect(width(for: .found(1), query: "abc") == empty)

        connections.setLayout(.sideBySide)
        connections.add(Connection(sessionID: nil, title: "Second", address: "", keyDescription: ""))
        connections.focus(pane: 0)
        connections.toggleBroadcast()
        let broadcast = width(for: .idle)
        #expect(broadcast > empty && broadcast <= 360)
        #expect(width(for: .found(2), query: "abc") == broadcast)
    }

    private func highlights(_ view: SSHTerminalView, rows: Range<Int>) -> [Int: IndexSet] {
        view.search.highlightedColumns(term: view.searchHighlightTerm, options: view.searchHighlightOptions, rows: rows)
    }

    @Test func everyOccurrenceIsHighlightedWhileOnlyOneIsSelected() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.feed(text: "error error\r\nERROR\r\n")
        #expect(view.find("error", upward: true, caseSensitive: false))
        let columns = highlights(view, rows: 0..<3)
        #expect(columns[0] == IndexSet(integersIn: 0..<5).union(IndexSet(integersIn: 6..<11)))
        #expect(columns[1] == IndexSet(integersIn: 0..<5))
        #expect(view.getSelection()?.lowercased() == "error")
        view.endFind()
        #expect(highlights(view, rows: 0..<3).isEmpty)
    }

    @Test func countsWrappedMatchesAndReportsTheCurrentIndex() async {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.resize(cols: 8, rows: 5)
        view.feed(text: "123456ERRORxxERROR\r\n界界error")
        let exact = await view.searchMatchCount("ERROR", caseSensitive: true)
        #expect(exact?.total == 2)
        #expect(exact?.current == nil)
        #expect(view.find("error", upward: false, caseSensitive: false))
        #expect(view.find("error", upward: false, caseSensitive: false))
        let all = await view.searchMatchCount("error", caseSensitive: false)
        #expect(all?.total == 3)
        #expect(all?.current == 2)
    }

    @Test func liveOutputUpdatesTheSearchStatusWithoutMovingTheSelection() async {
        let state = AppState()
        state.openFind()
        state.findQuery = "ready"
        let views = (0..<2).map { _ in SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300)) }
        state.find(in: views, upward: true)
        #expect(state.findStatus == .notFound)
        views[0].feed(text: "ready ready\r\n")
        let first = await state.recountFind(in: views)
        #expect(first?.total == 2)
        #expect(state.findStatus == .found(1))
        views[1].feed(text: "READY\r\n")
        let both = await state.recountFind(in: views)
        #expect(both?.total == 3)
        #expect(state.findStatus == .found(2))
        #expect(views.allSatisfy { !$0.selectionActive })
        for view in views { view.feed(text: "\u{1b}[2J") }
        let cleared = await state.recountFind(in: views)
        #expect(cleared?.total == 0)
        #expect(state.findStatus == .notFound)
    }

    @Test func reverseFindUsesTheSameNonOverlappingMatchesAsTheCounter() async {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.resize(cols: 8, rows: 3)
        view.feed(text: "\r\n1234567100000")
        for (upward, index) in [(true, 2), (true, 1), (true, 2), (false, 1), (false, 2)] {
            #expect(view.find("00", upward: upward, caseSensitive: true))
            let count = await view.searchMatchCount("00", caseSensitive: true)
            #expect(count?.total == 2)
            #expect(count?.current == index)
            #expect(view.getSelection() == "00")
        }
        #expect(highlights(view, rows: 2..<3)[2] == IndexSet(integersIn: 0..<4))
    }

    @Test func aSingleOverlappingMatchStillHasAnIndex() async {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.feed(text: "1000\r\n")
        #expect(view.find("00", upward: true, caseSensitive: true))
        let count = await view.searchMatchCount("00", caseSensitive: true)
        #expect(count?.total == 1)
        #expect(count?.current == 1)
    }

    @Test func livePreviewDoesNotMoveScrollbackOrCopyText() async throws {
        let (view, pasteboard) = terminal()
        defer { pasteboard.releaseGlobally() }
        view.feed(text: String(repeating: "ok\r\n", count: 100))
        view.scroll(toPosition: 0.5)
        let top = view.getTerminal().getTopVisibleRow()
        let state = AppState()
        state.findQuery = "ok"
        state.previewFind(in: [view])
        #expect(!view.selectionActive)
        #expect(view.getTerminal().getTopVisibleRow() == top)
        #expect(!highlights(view, rows: top..<(top + 3)).isEmpty)
        try await settle()
        #expect(pasteboard.string(forType: .string) == nil)
        state.closeFind()
        #expect(view.searchHighlightTerm.isEmpty)
    }

    @Test func highlightsFollowCaseChangesNewOutputAndScrollingPastManyMatches() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.scrollbackLines = 10_000
        view.feed(text: String(repeating: "error\r\n", count: 1500) + "ERROR\r\n")
        view.highlightFind("error", caseSensitive: true)
        #expect(highlights(view, rows: 1499..<1502)[1499] == IndexSet(integersIn: 0..<5))
        #expect(highlights(view, rows: 1499..<1502)[1500] == nil)
        view.highlightFind("error", caseSensitive: false)
        #expect(highlights(view, rows: 1499..<1502)[1500] == IndexSet(integersIn: 0..<5))
        #expect(highlights(view, rows: 1501..<1502).isEmpty)
        view.feed(text: "error")
        #expect(highlights(view, rows: 1501..<1502)[1501] == IndexSet(integersIn: 0..<5))
    }

    @Test func wrappedAndWideMatchesKeepTheirCellPositions() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.resize(cols: 8, rows: 4)
        view.feed(text: "123456error\r\n界error")
        view.highlightFind("error", caseSensitive: true)
        #expect(highlights(view, rows: 0..<3)[0] == IndexSet(integersIn: 6..<8))
        #expect(highlights(view, rows: 1..<3)[1] == IndexSet(integersIn: 0..<3), "include a match beginning above the viewport")
        #expect(highlights(view, rows: 0..<3)[2] == IndexSet(integersIn: 2..<7))
        view.resize(cols: 20, rows: 4)
        #expect(highlights(view, rows: 0..<3)[0] == IndexSet(integersIn: 6..<11))
    }

    @Test func longWrappedLineHighlightsOnlyTheViewportAndTracksScrolling() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 460))
        view.scrollbackLines = 10_000
        view.resize(cols: 100, rows: 30)
        view.feed(text: String(repeating: "s012345678", count: 8_000))
        view.highlightFind("s", caseSensitive: false)
        let expected = IndexSet(stride(from: 0, to: 100, by: 10))
        for rows in [770..<800, 769..<799, 780..<790, 760..<800, 0..<30] {
            let result = highlights(view, rows: rows)
            #expect(result.count == rows.count)
            #expect(rows.allSatisfy { result[$0] == expected })
        }
        #expect(!view.find("absent", upward: false, caseSensitive: false))
        #expect(view.find("s012", upward: false, caseSensitive: false))
        #expect(view.getSelection() == "s012")
    }

    @Test func bothEdgesOfTheViewportAndWideCharactersMapToTheRightCells() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.resize(cols: 8, rows: 5)
        view.feed(text: "123456ERRORxxERROR\r\n界界ERROR")
        view.highlightFind("error", caseSensitive: false)
        #expect(highlights(view, rows: 1..<2)[1] == IndexSet(integersIn: 0..<3).union(IndexSet(integersIn: 5..<8)))
        let shifted = highlights(view, rows: 1..<5)
        #expect(shifted[2] == IndexSet(integersIn: 0..<2))
        #expect(shifted[3] == IndexSet(integersIn: 4..<8))
        #expect(shifted[4] == IndexSet(integer: 0))
        view.highlightFind("界", caseSensitive: true)
        #expect(highlights(view, rows: 3..<4)[3] == IndexSet(integersIn: 0..<4))
    }

    @Test func closingPreviewKeepsAManualSelectionAndChangingTargetsClearsHighlights() {
        let (first, firstBoard) = terminal()
        let (second, secondBoard) = terminal()
        defer { firstBoard.releaseGlobally(); secondBoard.releaseGlobally() }
        let state = AppState()
        state.findQuery = "ok"
        state.previewFind(in: [first])
        first.selectAll(nil)
        let selected = first.getSelection()
        state.previewFind(in: [second])
        #expect(first.searchHighlightTerm.isEmpty)
        #expect(first.getSelection() == selected)
        #expect(second.searchHighlightTerm == "ok")
        state.closeFind()
        #expect(second.searchHighlightTerm.isEmpty)
    }
    private func terminal() -> (SSHTerminalView, NSPasteboard) {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("termstead-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        view.terminalPasteboard = pasteboard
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
