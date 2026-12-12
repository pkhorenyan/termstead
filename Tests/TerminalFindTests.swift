import AppKit
import Testing
@testable import SwiftTerm
@testable import Termstead

@MainActor
struct TerminalFindTests {
    @Test func marksStayBesideVisibleMatchesAndMoveWithScrolling() throws {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.scrollbackLines = 5000
        view.feed(text: (0..<1200).map { [10, 450, 1100].contains($0) ? "error \($0)" : "ok \($0)" }.joined(separator: "\r\n"))
        view.layoutSubtreeIfNeeded()
        let overview = try #require(view.searchOverviewView)
        view.highlightFind("error", caseSensitive: true)
        overview.refresh()
        #expect(overview.marks.isEmpty, "offscreen matches must not leave marks")
        view.scrollTo(row: 440)
        #expect(overview.marks.map(\.row) == [450])
        let cellHeight = view.getOptimalFrameSize().height / CGFloat(view.getTerminal().rows)
        let oldY = overview.y(forRow: 450)
        #expect(abs(oldY - 10.5 * cellHeight) < 0.01)
        view.scrollTo(row: 445)
        #expect(abs(overview.y(forRow: 450) - (oldY - 5 * cellHeight)) < 0.01)
        view.scrollTo(row: 1090)
        #expect(overview.marks.map(\.row) == [1100])
        view.scrollTo(row: 1110)
        #expect(overview.marks.isEmpty)

        view.feed(text: "\r\n" + String(repeating: "error\r\n", count: 2000))
        view.scroll(toPosition: 1)
        #expect(overview.marks.count > 1)
        #expect(overview.marks.count <= Int(ceil(overview.bounds.height / cellHeight)))
        #expect(Set(overview.marks.map(\.row)).count == overview.marks.count)
        view.endFind()
        #expect(overview.isHidden && overview.marks.isEmpty)
    }

    @Test func clickingOverviewSelectsAResultWithoutCopyingOrLosingItOnPreview() async throws {
        let (view, pasteboard) = terminal()
        defer { pasteboard.releaseGlobally() }
        view.feed(text: (0..<300).map { $0 == 200 ? "needle" : "line \($0)" }.joined(separator: "\r\n"))
        view.layoutSubtreeIfNeeded()
        view.scrollTo(row: 195)
        let state = AppState()
        state.findQuery = "needle"
        state.previewFind(in: [view])
        let overview = try #require(view.searchOverviewView)
        overview.refresh()
        let mark = try #require(overview.marks.first)
        #expect(overview.jump(at: NSPoint(x: 3, y: overview.y(forRow: mark.row))))
        #expect(view.showsMatch && view.getSelection() == "needle")
        state.previewFind(in: [view])
        #expect(view.getSelection() == "needle", "moving the find bar must not clear a marker click")
        try await settle()
        #expect(pasteboard.string(forType: .string) == nil)
        state.closeFind()
        #expect(overview.isHidden)
    }

    @Test func marksUpdateImmediatelyWithTheQueryAndNewOutput() throws {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.feed(text: "old\r\nnew")
        view.layoutSubtreeIfNeeded()
        let overview = try #require(view.searchOverviewView)
        view.highlightFind("old", caseSensitive: true)
        #expect(overview.marks.map(\.row) == [0])
        view.highlightFind("new", caseSensitive: true)
        #expect(overview.marks.map(\.row) == [1])
        view.feed(text: "\r\nnew")
        #expect(overview.marks.map(\.row) == [1, 2])
        view.endFind()
        #expect(overview.isHidden && overview.marks.isEmpty)
    }

    @Test func aWrappedVisibleContinuationHasAMarkAndSelectsTheWholeMatch() throws {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.resize(cols: 8, rows: 4)
        view.setFrameSize(view.getOptimalFrameSize().size)
        view.layoutSubtreeIfNeeded()
        view.feed(text: "123456error\r\n" + String(repeating: "ok\r\n", count: 20))
        view.scrollTo(row: 1)
        view.highlightFind("error", caseSensitive: true)
        let overview = try #require(view.searchOverviewView)
        let mark = try #require(overview.marks.first)
        #expect(mark.row == 1 && mark.result.row == 0)
        #expect(overview.jump(at: NSPoint(x: 3, y: overview.y(forRow: mark.row))))
        #expect(view.getSelection() == "error")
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
