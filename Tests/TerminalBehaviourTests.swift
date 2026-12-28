import AppKit
@testable import SwiftTerm
import Testing
@testable import Termstead

@MainActor
struct TerminalBehaviourTests {
    @Test func broadcastCaretsKeepBlinkingAcrossFocusChanges() throws {
        for shape in [ThemeStore.CursorShape.block, .underline, .bar] {
            let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
            view.applyCursor(shape: shape, blinks: true)
            let layer = try #require(view.caretView.layer)
            view.caretViewTracksFocus = false
            #expect(layer.animation(forKey: "opacity") != nil, "joining broadcast starts blinking")
            #expect(view.becomeFirstResponder())
            #expect(view.resignFirstResponder())
            #expect(layer.animation(forKey: "opacity") != nil, "broadcast recipients blink without keyboard focus")

            view.caretViewTracksFocus = true
            #expect(layer.animation(forKey: "opacity") == nil, "leaving broadcast restores inactive cursor behavior")
            #expect(view.becomeFirstResponder())
            #expect(layer.animation(forKey: "opacity") != nil)
            #expect(view.resignFirstResponder())
            #expect(layer.animation(forKey: "opacity") == nil)

            view.applyCursor(shape: shape, blinks: false)
            view.caretViewTracksFocus = false
            #expect(view.becomeFirstResponder())
            #expect(view.resignFirstResponder())
            #expect(layer.animation(forKey: "opacity") == nil, "broadcast honors steady cursor styles")
        }
    }

    @Test func broadcastBlinkingFollowsItsOwnWindow() throws {
        class TestWindow: NSWindow {
            var key = true
            override var isKeyWindow: Bool { key }
        }
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 480),
                                styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = SSHTerminalView(frame: window.contentView!.bounds)
        window.contentView!.addSubview(view)
        view.applyCursor(shape: .block, blinks: true)
        view.caretViewTracksFocus = false
        let layer = try #require(view.caretView.layer)
        #expect(layer.animation(forKey: "opacity") != nil)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: NSWindow())
        #expect(layer.animation(forKey: "opacity") != nil, "other windows must not stop this cursor")
        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(layer.animation(forKey: "opacity") == nil)
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(layer.animation(forKey: "opacity") != nil)
    }

    @Test func scrollingDownMovesEntireRowsInTheAlternateScreen() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        let terminal = view.getTerminal()
        view.feed(text: "\u{1b}[?1049h\u{1b}[1;1HHeader\r\nOriginal line\r\nAnother line\r\nDiscarded line\r\nFooter")
        view.feed(text: "\u{1b}[2;4r\u{1b}[2;1H\u{1b}[T\u{1b}[r")
        let rows = (0..<5).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) }
        #expect(rows == ["Header", "", "Original line", "Another line", "Footer"])
    }

    /// A loop rather than test arguments: SwiftTerm's `CursorStyle` is not
    /// `Sendable`, which parameterised tests require.
    @Test func cursorShapeAndBlinkMapToSwiftTerm() {
        let expected: [(ThemeStore.CursorShape, Bool, CursorStyle)] = [
            (.block, true, .blinkBlock), (.block, false, .steadyBlock),
            (.underline, true, .blinkUnderline), (.underline, false, .steadyUnderline),
            (.bar, true, .blinkBar), (.bar, false, .steadyBar),
        ]
        for (shape, blinks, style) in expected {
            #expect(SSHTerminalView.cursorStyle(shape: shape, blinks: blinks) == style)
        }
    }

    @Test func oneLineIsPastedWithoutAsking() {
        #expect(!SSHTerminalView.needsPasteConfirmation(for: "ls -la"))
        #expect(!SSHTerminalView.needsPasteConfirmation(for: "ls -la\n"))
        #expect(!SSHTerminalView.needsPasteConfirmation(for: "ls -la\r\n"))
    }

    @Test func severalLinesAsk() {
        #expect(SSHTerminalView.needsPasteConfirmation(for: "cd /tmp\nrm -rf build"))
        #expect(SSHTerminalView.needsPasteConfirmation(for: "a\r\nb\r\n"))
        #expect(SSHTerminalView.needsPasteConfirmation(for: "a\rb"))
    }

    private final class InputRecorder: LocalProcessTerminalView {
        var input: [String] = []

        override func send(source: TerminalView, data: ArraySlice<UInt8>) {
            input.append(String(decoding: data, as: UTF8.self))
        }
    }

    @Test func broadcastPasteNormalizesNewlinesAndUsesEachPanesMode() {
        let store = ConnectionStore()
        defer { store.closeAll() }
        store.setLayout(.sideBySide)
        let recorders = (0..<2).map { _ in InputRecorder(frame: .zero) }
        let views = recorders.enumerated().map { pane, recorder in
            store.focus(pane: pane)
            let tab = Connection(sessionID: nil, title: "Test", address: "", keyDescription: "")
            store.add(tab)
            let view = tab.terminalView
            view.startProcess(executable: "/bin/cat", args: [], environment: nil, execName: "cat")
            view.terminalDelegate = recorder
            return view
        }
        store.toggleBroadcast()
        #expect(store.isBroadcasting)

        let clipboard = "  café\r\n\n\tindented\r最後\n"
        let expected = "  café\r\r\tindented\r最後\r"
        views[0].sendPaste("café")
        views[0].feed(text: "\u{1b}[?2004h")
        views[0].sendPaste(clipboard)
        views[1].sendPaste(clipboard)

        let bracketed = "\u{1b}[200~" + expected + "\u{1b}[201~"
        #expect(recorders[0].input == ["café", bracketed, bracketed])
        #expect(recorders[1].input == ["café", expected, expected])
    }

    @Test func rightClickPastesOnlyWhenChosenAndUnmodified() {
        #expect(!SSHTerminalView.rightClickPastes(modifiers: [], setting: false))
        #expect(SSHTerminalView.rightClickPastes(modifiers: [], setting: true))
        #expect(!SSHTerminalView.rightClickPastes(modifiers: .control, setting: true))
        #expect(!SSHTerminalView.rightClickPastes(modifiers: .shift, setting: true))
        #expect(SSHTerminalView.rightClickPastes(modifiers: .command, setting: true))
    }

    @Test func aChangedCursorIsApplied() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.applyCursor(shape: .bar, blinks: false)
        #expect(view.getTerminal().options.cursorStyle == .steadyBar)
    }

    private func wheel(_ delta: Int32, units: CGScrollEventUnit = .line,
                       flags: CGEventFlags = [], phase: CGScrollPhase? = nil,
                       momentum: CGMomentumScrollPhase = .none) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                                        wheel1: delta, wheel2: 0, wheel3: 0))
        event.flags = flags
        if let phase {
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        }
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        event.location = CGPoint(x: 40, y: (NSScreen.main?.frame.height ?? 300) - 80)
        return try #require(NSEvent(cgEvent: event))
    }

    private func recordedTerminal() -> (SSHTerminalView, InputRecorder) {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let recorder = InputRecorder(frame: .zero)
        view.startProcess(executable: "/bin/cat", args: [], environment: nil, execName: "cat")
        view.terminalDelegate = recorder
        return (view, recorder)
    }

    private func fractionalWheel(_ delta: Double) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                        wheel1: 0, wheel2: 0, wheel3: 0))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: delta)
        let result = try #require(NSEvent(cgEvent: event))
        try #require(!result.hasPreciseScrollingDeltas && result.scrollingDeltaY == delta)
        return result
    }

    @Test func fractionalLineScrollingAccumulatesInBothDirections() throws {
        let view = terminalWithHistory(scrollback: 1000)
        view.scroll(toPosition: 0.5)
        let terminal = view.getTerminal()
        let start = terminal.getTopVisibleRow()
        for delta in [0.25, -0.25] {
            let before = terminal.getTopVisibleRow()
            for _ in 0..<3 { view.scrollWheel(with: try fractionalWheel(delta)) }
            #expect(terminal.getTopVisibleRow() == before, "a partial step must not move in either direction")
            view.scrollWheel(with: try fractionalWheel(delta))
            #expect(terminal.getTopVisibleRow() == before + (delta > 0 ? -1 : 1))
        }
        #expect(terminal.getTopVisibleRow() == start)
        view.scrollWheel(with: try wheel(2))
        #expect(terminal.getTopVisibleRow() == start - 3, "keep ordinary mouse-wheel acceleration")
        view.scrollWheel(with: try wheel(-2))
        #expect(terminal.getTopVisibleRow() == start)
    }

    @Test func fractionalLineScrollingWorksForTerminalApplications() throws {
        let (view, recorder) = recordedTerminal()
        defer { view.terminate() }
        view.feed(text: "\u{1b}[?1049h")
        view.scrollWheel(with: try fractionalWheel(0.5))
        #expect(recorder.input.isEmpty)
        view.scrollWheel(with: try fractionalWheel(0.5))
        #expect(recorder.input == ["\u{1b}[A"])

        view.feed(text: "\u{1b}[?1000h\u{1b}[?1006h")
        recorder.input = []
        view.scrollWheel(with: try fractionalWheel(-0.5))
        #expect(recorder.input.isEmpty)
        view.scrollWheel(with: try fractionalWheel(-0.5))
        #expect(recorder.input.count == 1)
        #expect(recorder.input.first?.hasPrefix("\u{1b}[<65;") == true)
    }

    @Test func changingScrollUnitsDiscardsTheOldRemainder() throws {
        let view = terminalWithHistory(scrollback: 1000)
        let terminal = view.getTerminal()
        let start = terminal.getTopVisibleRow()
        let rowHeight = view.getOptimalFrameSize().height / CGFloat(terminal.rows)
        view.scrollWheel(with: try wheel(Int32(ceil(rowHeight)) - 1, units: .pixel))
        view.scrollWheel(with: try fractionalWheel(0.75))
        #expect(terminal.getTopVisibleRow() == start, "pixel remainders must not turn into line deltas")
        view.scrollWheel(with: try wheel(1, units: .pixel))
        #expect(terminal.getTopVisibleRow() == start, "line remainders must not turn into pixels")
    }

    @Test func fullScreenScrollingUsesTheCursorModeAndHonorsTheSetting() throws {
        let (view, recorder) = recordedTerminal()
        defer { view.terminate() }
        view.feed(text: "\u{1b}[?1049h")
        view.scrollWheel(with: try wheel(1))
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input == ["\u{1b}[A", "\u{1b}[B"])

        recorder.input = []
        view.feed(text: "\u{1b}[?1h")
        view.scrollWheel(with: try wheel(1))
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input == ["\u{1b}OA", "\u{1b}OB"])

        recorder.input = []
        view.scrollWithArrowKeys = false
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input.isEmpty)
        view.scrollWithArrowKeys = true
        view.feed(text: "\u{1b}[?1049l")
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input.isEmpty, "Arrow scrolling is confined to the alternate screen")
    }

    @Test func applicationsCanDisableEnableAndQueryAlternateScrolling() throws {
        let (view, recorder) = recordedTerminal()
        defer { view.terminate() }
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1007l\u{1b}[?1007$p")
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input == ["\u{1b}[?1007;2$y"])

        recorder.input = []
        view.feed(text: "\u{1b}[?1007h\u{1b}[?1007$p")
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input == ["\u{1b}[?1007;1$y", "\u{1b}[B"])

        view.feed(text: "\u{1b}[?1007l\u{1b}c\u{1b}[?1049h")
        recorder.input = []
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input == ["\u{1b}[B"], "Reset restores alternate scrolling")
    }

    @Test func mouseWheelReportsKeepTheirPositionAndWorkWithArrowScrollingDisabled() throws {
        let (view, recorder) = recordedTerminal()
        defer { view.terminate() }
        view.scrollWithArrowKeys = false
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1000h\u{1b}[?1006h")
        view.scrollWheel(with: try wheel(1))
        view.scrollWheel(with: try wheel(-1, flags: [.maskControl]))
        try #require(recorder.input.count == 2)
        let upward = recorder.input[0]
        #expect(upward.hasPrefix("\u{1b}[<64;"))
        #expect(upward.hasSuffix("M"))
        #expect(recorder.input[1] == upward.replacingOccurrences(of: "<64;", with: "<81;"))

        recorder.input = []
        view.scrollWithArrowKeys = true
        view.scrollWheel(with: try wheel(-1))
        #expect(recorder.input == [upward.replacingOccurrences(of: "<64;", with: "<65;")],
                "Mouse reporting takes priority over cursor keys")

        recorder.input = []
        view.feed(text: "\u{1b}[?1006l\u{1b}[?1000h")
        view.scrollWheel(with: try wheel(1))
        #expect(recorder.input.first?.hasPrefix("\u{1b}[M`") == true,
                "Wheel input also supports the legacy mouse encoding")
        #expect(recorder.input.count == 1, "The wheel has no button-release event")
        view.getTerminal().sendEvent(buttonFlags: 64, x: 300, y: 300)
        #expect(recorder.input.count == 2, "Legacy coordinates beyond its limit must not trap")
    }

    @Test func trackpadScrollingAccumulatesSmallMovements() throws {
        let (view, recorder) = recordedTerminal()
        defer { view.terminate() }
        view.feed(text: "\u{1b}[?1049h")
        let event = try wheel(-1, units: .pixel)
        try #require(event.hasPreciseScrollingDeltas)
        view.scrollWheel(with: event)
        #expect(recorder.input.isEmpty)
        for _ in 0..<100 { view.scrollWheel(with: event) }
        let arrows = recorder.input.joined()
        #expect(arrows.contains("\u{1b}[B"))
        #expect(arrows.count < 60, "A pixel of movement must not become a cursor key")

        recorder.input = []
        view.scrollWithArrowKeys = false
        view.scrollWithArrowKeys = true
        view.scrollWheel(with: event)
        #expect(recorder.input.isEmpty, "Changing the setting discards a partial scroll")
    }

    @Test func scrollingStaysInItsPaneWhileTypedKeysStillBroadcast() async throws {
        let store = ConnectionStore()
        defer { store.closeAll() }
        store.setLayout(.sideBySide)
        var output = ["", ""]
        let views = (0..<2).map { pane in
            store.focus(pane: pane)
            let tab = Connection(sessionID: nil, title: "Test", address: "", keyDescription: "")
            store.add(tab)
            let view = tab.terminalView
            view.onOutput = { output[pane] += String(decoding: $0, as: UTF8.self) }
            view.startProcess(executable: "/bin/sh", args: ["-c", "stty raw -echo; printf READY; exec /bin/cat"],
                              environment: nil, execName: "sh")
            view.eventInProgress = { nil }
            return view
        }
        for _ in 0..<100 where !output.allSatisfy({ $0.contains("READY") }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(output.allSatisfy { $0.contains("READY") })
        output = ["", ""]
        store.toggleBroadcast()
        try #require(store.isBroadcasting)

        views[0].feed(text: "\u{1b}[?1049h")
        views[0].scrollWheel(with: try wheel(-1))
        for _ in 0..<100 where output[0].isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(output[0] == "\u{1b}[B")
        #expect(output[1].isEmpty)

        output = ["", ""]
        views[0].feed(text: "\u{1b}[?1000h\u{1b}[?1006h")
        views[0].scrollWheel(with: try wheel(-1))
        for _ in 0..<100 where output[0].isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(output[0].hasPrefix("\u{1b}[<65;"))
        #expect(output[1].isEmpty)

        views[0].send(txt: "x")
        for _ in 0..<100 where !output[1].contains("x") {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(output[1] == "x", "Ordinary typing must still broadcast")
    }

    @Test func broadcastTypingReturnsParticipatingPanesToLiveInput() {
        let store = ConnectionStore()
        defer { store.closeAll() }
        store.setLayout(.grid)
        let views = (0..<4).map { pane in
            store.focus(pane: pane)
            let tab = Connection(sessionID: nil, title: "Test", address: "", keyDescription: "")
            store.add(tab)
            let view = tab.terminalView
            view.startProcess(executable: "/bin/cat", args: [], environment: nil, execName: "cat")
            view.eventInProgress = { nil }
            view.feed(text: (1...200).map { "line \($0)\r\n" }.joined())
            view.scrollUp(lines: 30)
            return view
        }
        let readingRows = views.map { $0.getTerminal().getTopVisibleRow() }
        for (index, view) in views.enumerated() {
            view.feed(text: "output while reading\r\n")
            #expect(view.getTerminal().getTopVisibleRow() == readingRows[index])
        }
        store.focus(pane: 0)
        store.toggleBroadcast()
        store.toggleBroadcast(pane: 2)

        views[0].send(txt: "hello")

        for pane in [0, 1, 3] {
            let view = views[pane]
            #expect(view.getTerminal().getTopVisibleRow() > readingRows[pane])
            let liveRow = view.getTerminal().getTopVisibleRow()
            view.feed(text: "output after typing\r\n")
            #expect(view.getTerminal().getTopVisibleRow() == liveRow + 1)
        }
        #expect(views[2].getTerminal().getTopVisibleRow() == readingRows[2],
                "A pane excluded from Broadcast Input keeps its reading position")
    }

    private func terminalWithHistory(scrollback: Int) -> SSHTerminalView {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        view.scrollbackLines = scrollback
        view.feed(text: (1...200).map { "line \($0)\r\n" }.joined())
        return view
    }

    @Test func theWheelHoldsScrollbackUntilReturningToLiveOutput() throws {
        let view = terminalWithHistory(scrollback: 1000)
        let terminal = view.getTerminal()
        let bottom = terminal.getTopVisibleRow()
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                        wheel1: 3, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
        view.scrollWheel(with: event)
        let readingRow = terminal.getTopVisibleRow()
        try #require(readingRow < bottom)
        view.feed(text: "new output\r\n")
        #expect(terminal.getTopVisibleRow() == readingRow)

        view.scrollDown(lines: 1000)
        let liveRow = terminal.getTopVisibleRow()
        #expect(liveRow == bottom + 1)
        view.feed(text: "live again\r\n")
        #expect(terminal.getTopVisibleRow() == liveRow + 1)
    }

    @Test func trackpadScrollbackMovesByAccumulatedCellHeights() throws {
        let view = terminalWithHistory(scrollback: 1000)
        let terminal = view.getTerminal()
        let bottom = terminal.getTopVisibleRow()
        let rowHeight = view.getOptimalFrameSize().height / CGFloat(terminal.rows)
        let onePixel = try wheel(1, units: .pixel)
        try #require(onePixel.hasPreciseScrollingDeltas)
        try #require(onePixel.scrollingDeltaY == 1)

        view.scrollWheel(with: onePixel)
        #expect(terminal.getTopVisibleRow() == bottom)
        let pixels = Int(ceil(rowHeight * 3))
        for _ in 1..<pixels { view.scrollWheel(with: onePixel) }
        #expect(terminal.getTopVisibleRow() == bottom - 3)

        view.scrollWheel(with: try wheel(Int32(-pixels), units: .pixel))
        #expect(terminal.getTopVisibleRow() == bottom)

        // A fast event carrying the same distance must travel the same rows.
        view.scrollWheel(with: try wheel(Int32(pixels), units: .pixel))
        #expect(terminal.getTopVisibleRow() == bottom - 3)
    }

    @Test func trackpadScrollbackStartsFreshAndCarriesMovementIntoMomentum() throws {
        let view = terminalWithHistory(scrollback: 1000)
        let terminal = view.getTerminal()
        let bottom = terminal.getTopVisibleRow()
        let rowHeight = view.getOptimalFrameSize().height / CGFloat(terminal.rows)
        let almostOneRow = Int32(ceil(rowHeight)) - 1

        view.scrollWheel(with: try wheel(almostOneRow, units: .pixel, phase: .changed))
        view.scrollWheel(with: try wheel(0, units: .pixel, phase: .began))
        view.scrollWheel(with: try wheel(almostOneRow, units: .pixel, phase: .changed))
        #expect(terminal.getTopVisibleRow() == bottom)

        view.scrollWheel(with: try wheel(0, units: .pixel, phase: .ended))
        view.scrollWheel(with: try wheel(1, units: .pixel, momentum: .begin))
        #expect(terminal.getTopVisibleRow() == bottom - 1)
    }

    @Test func theScrollbarKeepsTheSameTextWhenFullHistoryRollsOver() throws {
        let view = terminalWithHistory(scrollback: 40)
        let terminal = view.getTerminal()
        view.scroll(toPosition: 0.5)
        let readingRow = terminal.getTopVisibleRow()
        try #require(readingRow > 0)
        let firstLine = try #require(terminal.getLine(row: 0)).translateToString(trimRight: true)
        view.feed(text: "new output\r\n")
        #expect(terminal.getTopVisibleRow() == readingRow - 1)
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == firstLine)

        view.scroll(toPosition: 0)
        let oldest = terminal.getLine(row: 0)?.translateToString(trimRight: true)
        view.feed(text: "one more line\r\n")
        #expect(terminal.getTopVisibleRow() == 0)
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) != oldest)
    }

    @Test(arguments: [1000, 1002, 1003])
    func undoAfterPasteAndRedrawSendsExactlyOneKey(_ mouseMode: Int) {
        let (view, recorder) = recordedTerminal()
        defer { view.terminate() }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.terminalPasteboard = board
        view.confirmMultilinePaste = false
        view.feed(text: "\u{1b}[?2004h\u{1b}[>7u\u{1b}[?\(mouseMode)h")
        let text = "строка 👨‍💻\r\n" + String(repeating: "abc", count: 1000)
        board.setString(text, forType: .string)
        view.send(txt: "prefix ")
        view.paste(view)
        board.clearContents()
        board.setString("other clipboard contents", forType: .string)
        for line in 1...25 {
            view.feed(text: "\u{1b}[1;1H\u{1b}[2Kprogress \(line)\r\n")
        }
        view.undo(nil)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\r")
        #expect(recorder.input == ["prefix ", "\u{1b}[200~" + normalized + "\u{1b}[201~", "\u{1b}[122;9u"])
        #expect(board.string(forType: .string) == "other clipboard contents")
    }

    @Test func undoIsSilentWhenTheProgramDoesNotRequestIt() {
        let (view, recorder) = recordedTerminal()
        defer { view.terminate() }
        for mode in ["", "?2004h", "?u", ">6u", "<u", ">7u\u{1b}[<1u", "=0u"] {
            if !mode.isEmpty { view.feed(text: "\u{1b}[" + mode) }
            view.undo(nil)
            #expect(recorder.input.isEmpty, "Unexpected input after \(mode)")
        }
    }

    @Test func zoomAndResizeKeepTheProgramsKeyboardMode() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let terminal = view.getTerminal()
        view.feed(text: "\u{1b}[>7u")
        view.font = .monospacedSystemFont(ofSize: 20, weight: .regular)
        #expect(terminal.reportsCommandKeys)
        view.resize(cols: 82, rows: 24)
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[!p")
        #expect(!terminal.reportsCommandKeys, "A soft reset from the program clears its mode")
    }

    @Test func keyboardRequestsMayCrossReadsButNotProcessBoundaries() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let terminal = view.getTerminal()
        view.feed(text: "\u{1b}[>7")
        view.startProcess(executable: "/bin/cat", args: [], environment: nil, execName: "cat")
        defer { view.terminate() }
        view.feed(text: "u")
        #expect(!terminal.reportsCommandKeys)
        for byte in "\u{1b}[>7u".utf8 { view.feed(byteArray: [byte][...]) }
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[<")
        view.feed(text: "u")
        #expect(!terminal.reportsCommandKeys)
    }

    @Test func commandKeysFollowTheKittyDisambiguationFlag() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let terminal = view.getTerminal()
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[=7;1u")
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[=6;1u")
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[=1;2u")
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[=2;2u\u{1b}[=4;3u")
        #expect(terminal.reportsCommandKeys, "Changing unrelated flags keeps disambiguation enabled")
        view.feed(text: "\u{1b}[=1;3u")
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[=7u")
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[=8u")
        #expect(terminal.reportsCommandKeys, "Report all keys also includes Command")
        view.feed(text: "\u{1b}[=0u")
        #expect(!terminal.reportsCommandKeys)
    }

    @Test func nestedProgramsRestoreThePreviousKeyboardFlags() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let terminal = view.getTerminal()
        view.feed(text: "\u{1b}[>1u\u{1b}[>2u")
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[<u")
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[>7u\u{1b}[<2u")
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[>1u\u{1b}[>7u\u{1b}[<9999u")
        #expect(!terminal.reportsCommandKeys, "Popping past the stack restores the default")
    }

    @Test func keyboardFlagsAreSeparateForEachScreenAndClearedOnReset() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let terminal = view.getTerminal()
        view.feed(text: "\u{1b}[>1u\u{1b}[?1049h")
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[>7u")
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[<u")
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[?1049l")
        #expect(terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[>7u")
        terminal.resetToInitialState()
        #expect(!terminal.reportsCommandKeys)
        view.feed(text: "\u{1b}[<u")
        #expect(!terminal.reportsCommandKeys, "A reset also clears saved flags")
    }

    @Test func onlyBareCSIURestoresTheCursor() {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let terminal = view.getTerminal()
        view.feed(text: "\u{1b}[2;3H\u{1b}[s\u{1b}[5;6H")
        for sequence in ["\u{1b}[>7u", "\u{1b}[?u"] {
            view.feed(text: sequence)
            #expect(terminal.getCursorLocation() == (5, 4))
            #expect(terminal.reportsCommandKeys)
        }
        view.feed(text: "\u{1b}[u")
        #expect(terminal.getCursorLocation() == (2, 1))
        #expect(terminal.reportsCommandKeys)
    }
}
