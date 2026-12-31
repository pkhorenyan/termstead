import AppKit
import Testing
@testable import Termstead

@MainActor
struct CopyOnSelectTests {
    private func terminal(copyOnSelect: Bool) -> (SSHTerminalView, NSPasteboard) {
        let view = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("termstead-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        view.terminalPasteboard = pasteboard
        view.copyOnSelect = copyOnSelect
        view.feed(text: "hello from the lab\r\n")
        return (view, pasteboard)
    }

    private func settle() async throws {
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test(arguments: [false, true])
    func optionDragCopiesVisibleColumns(tracking: Bool) throws {
        let (view, pasteboard) = terminal(copyOnSelect: false)
        defer { pasteboard.releaseGlobally() }
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        if tracking { view.feed(text: "\u{1b}[?1002h") }
        let pixels = try #require(view.cellSizeInPixels(source: view.getTerminal()))
        let scale = window.backingScaleFactor
        func mouse(_ type: NSEvent.EventType, _ col: Int, _ row: Int) throws -> NSEvent {
            let x = (CGFloat(col) + 0.2) * CGFloat(pixels.width) / scale
            let y = (CGFloat(row) + 0.5) * CGFloat(pixels.height) / scale
            let point = NSPoint(x: x, y: view.bounds.maxY - y)
            let flags: NSEvent.ModifierFlags = tracking ? [.shift, .option] : .option
            return try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                modifierFlags: type == .leftMouseDown ? flags : [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let prefix = String(repeating: "x", count: view.getTerminal().cols - 6)
        view.feed(text: "\u{1b}[HxxABCD" + prefix + "x界Zxy\r\nxxQ")
        view.mouseDown(with: try mouse(.leftMouseDown, 4, 2))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 2, 0))
        view.mouseUp(with: try mouse(.leftMouseUp, 2, 0))
        view.copy(view)
        #expect(pasteboard.string(forType: .string) == "AB\n界Z\nQ ")
        view.selectAll(nil)
        #expect(view.getSelection()?.contains("xxABCD") == true)
    }

    @Test func selectingCopies() async throws {
        let (view, pasteboard) = terminal(copyOnSelect: true)
        defer { pasteboard.releaseGlobally() }
        view.selectAll(nil)
        try await settle()
        #expect(pasteboard.string(forType: .string)?.contains("hello from the lab") == true)
    }

    @Test func offMeansOff() async throws {
        let (view, pasteboard) = terminal(copyOnSelect: false)
        defer { pasteboard.releaseGlobally() }
        view.selectAll(nil)
        try await settle()
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func emptySelectionPreservesTheClipboard() {
        let (view, pasteboard) = terminal(copyOnSelect: false)
        defer { pasteboard.releaseGlobally() }
        let empty = SSHTerminalView(frame: view.frame)
        empty.copyOnSelect = false
        empty.terminalPasteboard = pasteboard
        pasteboard.setString("existing clipboard", forType: .string)
        empty.selectAll(nil)
        empty.copy(empty)
        #expect(pasteboard.string(forType: .string) == "existing clipboard")
    }

    @Test(arguments: [1000, 1002, 1003])
    func shiftDragSelectsLocallyWhileTheApplicationTracksTheMouse(_ mode: Int) throws {
        let (view, pasteboard) = terminal(copyOnSelect: true)
        defer { pasteboard.releaseGlobally() }
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.feed(text: "\u{1b}[?1049h\u{1b}[?\(mode)h\u{1b}[?1006h\u{1b}[Hhello world")
        var reports: [String] = []
        view.onInputWhileStopped = { reports.append(String(decoding: $0, as: UTF8.self)) }
        let pixels = try #require(view.cellSizeInPixels(source: view.getTerminal()))
        let width = CGFloat(pixels.width) / window.backingScaleFactor
        func mouse(_ type: NSEvent.EventType, _ column: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            let point = NSPoint(x: (CGFloat(column) + 0.1) * width, y: view.bounds.maxY - 6)
            return NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }

        view.mouseDown(with: mouse(.leftMouseDown, 0, .shift))
        view.mouseDragged(with: mouse(.leftMouseDragged, 5))
        view.feed(text: "\u{1b}[2;1Hstatus update\r\n")
        #expect(pasteboard.string(forType: .string) == nil)
        view.mouseUp(with: mouse(.leftMouseUp, 5))
        #expect(reports.isEmpty)
        #expect(view.getSelection() == "hello")
        #expect(pasteboard.string(forType: .string) == "hello")
        #expect(view.menu(for: mouse(.rightMouseDown, 1))?.item(withTitle: "Copy")?.isEnabled == true)

        // A second drag starts afresh. With automatic copy off, ⌘C still works.
        view.copyOnSelect = false
        view.mouseDown(with: mouse(.leftMouseDown, 6, .shift))
        view.mouseDragged(with: mouse(.leftMouseDragged, 11, .shift))
        view.mouseUp(with: mouse(.leftMouseUp, 11, .shift))
        #expect(reports.isEmpty)

        // A live display can refresh several times before the user presses ⌘C.
        view.feed(byteArray: Array("\u{1b}[2;1Hother row\r\n".utf8)[...])
        #expect(view.selectionActive)
        #expect(view.getSelection() == "world")
        #expect(view.menu(for: mouse(.rightMouseDown, 6))?.item(withTitle: "Copy")?.isEnabled == true)
        view.feed(text: "\u{1b}[1;7Hother")
        let copy = NSMenuItem(title: "Copy", action: #selector(SSHTerminalView.copy(_:)), keyEquivalent: "c")
        #expect(view.validateUserInterfaceItem(copy))
        #expect(pasteboard.string(forType: .string) == "hello")
        view.copy(view)
        #expect(pasteboard.string(forType: .string) == "world")

        // Pressing Shift after the initial click must not steal an application's drag.
        view.mouseDown(with: mouse(.leftMouseDown, 0))
        view.mouseDragged(with: mouse(.leftMouseDragged, 5, .shift))
        view.mouseUp(with: mouse(.leftMouseUp, 5, .shift))
        #expect(reports.first?.hasSuffix("M") == true)
        #expect(reports.last?.hasSuffix("m") == true)
        #expect(!view.selectionActive)
        #expect(view.getSelection() == nil)
        #expect(!view.validateUserInterfaceItem(copy))
    }

    @Test(arguments: ["\u{1b}[?1002l", "\u{1b}[?1049l"])
    func manualSelectionEndsWithMouseTrackingOrTheAlternateScreen(_ exit: String) throws {
        let (view, pasteboard) = terminal(copyOnSelect: false)
        defer { pasteboard.releaseGlobally() }
        view.feed(text: "\u{1b}[?1049h\u{1b}[?1002h\u{1b}[Hhello")
        func click(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: 2, y: view.bounds.maxY - 5),
                modifierFlags: .shift, timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 2, pressure: 1)!
        }
        view.mouseDown(with: click(.leftMouseDown))
        view.mouseUp(with: click(.leftMouseUp))
        view.feed(text: "\u{1b}[2;1Hrefresh")
        #expect(view.getSelection() == "hello")
        view.feed(text: exit)
        #expect(!view.selectionActive)
        view.copy(view)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func doubleClickOnEitherCellOfAnEmojiCopiesIt() throws {
        let (view, pasteboard) = terminal(copyOnSelect: false)
        defer { pasteboard.releaseGlobally() }
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.feed(text: "\u{1b}[H🙂!")
        let pixels = try #require(view.cellSizeInPixels(source: view.getTerminal()))
        let width = CGFloat(pixels.width) / window.backingScaleFactor
        for column in 0...1 {
            let point = NSPoint(x: (CGFloat(column) + 0.5) * width, y: view.bounds.maxY - 6)
            let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown,
                location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 2, pressure: 1))
            view.mouseDown(with: click)
            #expect(view.getSelection() == "🙂")
            view.copy(view)
            #expect(pasteboard.string(forType: .string) == "🙂")
        }
    }
}
