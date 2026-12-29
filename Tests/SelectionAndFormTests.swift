import AppKit
import SwiftUI
import Testing
@testable import Termstead

@MainActor
struct SidebarSelectionTests {
    @Test func aGroupAndASessionAreNeverSelectedTogether() {
        let store = SessionStore.sample()
        store.select(session: "nas")
        store.select(group: "web")
        #expect(store.selectedID == nil)
        #expect(store.selectedGroupID == "web")

        store.select(session: "nas")
        #expect(store.selectedGroupID == nil)
        #expect(store.selectedID == "nas")
    }

    @Test func aPinnedRowAndItsTreeRowAreSeparatePlaces() {
        let store = SessionStore.sample()
        store.select(session: "prod-web-01", inPinned: true)
        #expect(store.selection == .session("prod-web-01", inPinned: true))
        #expect(store.selection != .session("prod-web-01", inPinned: false))
        // Commands still know which session it is.
        #expect(store.selectedID == "prod-web-01")
    }

    @Test func renamingKeepsTheSelectionWhereItWas() {
        let store = SessionStore.sample()
        store.select(session: "nas", inPinned: true)
        var edited = store.session("nas")!
        edited.id = "nas-2"
        store.applySessionEdits(originalID: "nas", updated: edited, parentID: nil)
        #expect(store.selection == .session("nas-2", inPinned: true))
    }
}

/// The form runs app-modal without starving the main queue: terminal output
/// and SwiftUI updates both arrive through it.
@MainActor
@Suite(.serialized)
struct FormModalityTests {
    /// A plain window for a test. Created from Swift, an NSWindow is released
    /// on close by default on top of ARC's own release, and its close animation
    /// then touches freed memory — a crash that looks like the code under test.
    private func testWindow(_ rect: NSRect, _ style: NSWindow.StyleMask) -> NSWindow {
        let window = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        return window
    }

    private func settle(until condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func sessionWindowKeepsItsFrameWhenSwitchingProtocols() async throws {
        let host = FormWindowHost()
        defer { host.dismiss() }
        host.present(route: .newSession(parentGroupID: nil), theme: .graphite, themeStore: ThemeStore(),
                     sessionStore: .sample(), connectionStore: ConnectionStore())
        try await settle { NSApp.modalWindow != nil }
        let window = try #require(NSApp.modalWindow)
        let content = try #require(window.contentView)
        try await Task.sleep(for: .milliseconds(150))
        let initial = window.frame
        #expect(window.contentLayoutRect.size == SessionSheet.contentSize)
        let protocols = SessionKind.allCases
        let pickerWidth = SessionSheet.protocolPickerWidth
        var reference: [NSColor]?
        for index in protocols.indices.reversed() {
            let x = content.bounds.width - 28 - pickerWidth + (CGFloat(index) + 0.5) * pickerWidth / CGFloat(protocols.count)
            let y = window.contentLayoutRect.maxY - 24
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.frame == initial, "Window moved or resized for \(protocols[index])")
            content.layoutSubtreeIfNeeded()
            let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / content.bounds.width
            // Compare the rendered header, first field and footer, including
            // their edges, independently of the outer window frame.
            let edges = try (0..<image.pixelsHigh).compactMap { row -> NSColor? in
                let y = CGFloat(row) / scale
                if y < 74 || y > content.bounds.height - 90 {
                    return try #require(image.colorAt(x: Int(12 * scale), y: row))
                }
                if y > 105 && y < 165 {
                    return try #require(image.colorAt(x: Int(290 * scale), y: row))
                }
                return nil
            }
            if let reference {
                let changed = edges.indices.filter { edges[$0] != reference[$0] }
                #expect(changed.isEmpty, "Shift for \(protocols[index]) at \(changed.prefix(8))")
            } else {
                reference = edges
            }
            // Sample the selected segment's fill outside the text.
            let row = Int((content.bounds.height - y + 10) * scale)
            let selected = try #require(image.colorAt(x: Int(x * scale), y: row))
            let other = index == 0 ? 1 : 0
            let otherX = content.bounds.width - 28 - pickerWidth + (CGFloat(other) + 0.5) * pickerWidth / CGFloat(protocols.count)
            #expect(selected != image.colorAt(x: Int(otherX * scale), y: row),
                    "Protocol selector did not change for \(protocols[index])")
        }
    }

    @Test func agentWarningDoesNotMoveTheSSHFieldsSideways() async throws {
        let host = FormWindowHost()
        defer { host.dismiss() }
        host.present(route: .newSession(parentGroupID: nil), theme: .graphite, themeStore: ThemeStore(),
                     sessionStore: .sample(), connectionStore: ConnectionStore())
        try await settle { NSApp.modalWindow != nil }
        let window = try #require(NSApp.modalWindow)
        let content = try #require(window.contentView)
        try await Task.sleep(for: .milliseconds(200))

        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: content.bounds.height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        func fieldEdges() throws -> [NSColor] {
            content.layoutSubtreeIfNeeded()
            let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / content.bounds.width
            let y = Int((content.bounds.height - window.contentLayoutRect.maxY + 120) * scale)
            return try (380..<800).map { try #require(image.colorAt(x: Int(CGFloat($0) * scale), y: y)) }
        }
        func scroller(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.verticalScroller is SlimScroller { return scroll }
            return view.subviews.lazy.compactMap { scroller(in: $0) }.first
        }
        let scroll = try #require(scroller(in: content))
        let document = try #require(scroll.documentView)
        #expect(document.frame.height <= scroll.contentSize.height)
        let off = try fieldEdges()
        try await click(390, 305)
        try await click(590, 350)
        #expect(document.frame.height > scroll.contentSize.height)
        #expect(try fieldEdges() == off)
        try await click(724, 350)
        #expect(document.frame.height > scroll.contentSize.height)
        let on = try fieldEdges()
        let diff = off.indices.filter { off[$0] != on[$0] }
        #expect(diff.isEmpty, "shift \(diff.prefix(12))")
        #expect(scroll.scrollerStyle == .legacy)
        let bar = try #require(scroll.verticalScroller)
        #expect(!bar.isHidden)
        let knob = bar.rect(for: .knob)
        #expect(!knob.isEmpty)
        let point = bar.convert(NSPoint(x: knob.midX, y: knob.midY), to: content)
        #expect(content.hitTest(point) === bar)
        func mouse(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let drop = NSPoint(x: point.x, y: point.y - 30)
        NSApp.postEvent(try mouse(.leftMouseUp, at: drop), atStart: true)
        NSApp.postEvent(try mouse(.leftMouseDragged, at: drop), atStart: true)
        window.sendEvent(try mouse(.leftMouseDown, at: point))
        #expect(scroll.contentView.bounds.minY > 0)

        // Exercise both discrete wheel ticks and the small, phased deltas
        // a trackpad sends over the form, without moving the real pointer.
        func wheel(_ delta: Int32, units: CGScrollEventUnit, phase: CGScrollPhase? = nil) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                                             wheel1: delta, wheel2: 0, wheel3: 0))
            if let phase {
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            }
            let target = NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY)
            let screen = window.convertPoint(toScreen: scroll.convert(target, to: nil))
            event.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
            scroll.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        scroll.contentView.scroll(to: .zero)
        try wheel(-2, units: .line)
        try await settle { scroll.contentView.bounds.minY > 0 }
        #expect(scroll.contentView.bounds.minY > 0)
        try await Task.sleep(for: .milliseconds(350))
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try wheel(-2, units: .pixel, phase: .began)
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(16))
            try wheel(-2, units: .pixel, phase: .changed)
        }
        try wheel(0, units: .pixel, phase: .ended)
        try await settle { scroll.contentView.bounds.minY > 0 }
        #expect(scroll.contentView.bounds.minY > 0)
        host.dismiss()
        try await settle { NSApp.modalWindow == nil }
    }

    @Test func snippetFormsKeepTheFooterInsideTheWindow() async throws {
        let snippet = Snippet(name: "Find large files", text: "du -ah . | sort -rh | head -20", pressReturn: false)
        let store = SnippetStore(url: nil, snippets: [snippet])
        for id in [nil, snippet.id] {
            let host = FormWindowHost()
            defer { host.dismiss() }
            host.present(route: .snippet(id: id), theme: .graphite, themeStore: ThemeStore(),
                         sessionStore: .sample(), connectionStore: ConnectionStore(), snippetStore: store)
            try await settle { NSApp.modalWindow != nil }
            let window = try #require(NSApp.modalWindow)
            let content = try #require(window.contentView)
            content.layoutSubtreeIfNeeded()
            let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: image)
            // Sample the right padding inside Save, away from its text.
            // The 36pt button should have 16pt of clear space above and below.
            let scale = CGFloat(image.pixelsHigh) / content.bounds.height
            func pixel(_ fromBottom: CGFloat) throws -> NSColor {
                try #require(image.colorAt(x: image.pixelsWide - Int(36 * scale),
                                           y: image.pixelsHigh - Int(fromBottom * scale)))
            }
            let background = try pixel(60)
            #expect(try pixel(8) == background)
            #expect(try pixel(22) != background)
            #expect(try pixel(46) != background)
        }
    }

    @Test func filePropertiesCanMoveAndCloseWhenTheSourceChanges() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }
        let browser = FileBrowser(connection: nil)
        let file = RemoteFile(name: "report", path: "/report", kind: .file, size: 12, modified: nil,
                              permissions: "", owner: "", group: "")
        let host = FormWindowHost()
        host.parent = parent
        defer { host.dismiss() }
        var closed = false
        host.onClose = { closed = true }
        host.present(route: .fileProperties(file: file, browser: browser, revision: browser.sourceRevision),
                     theme: .graphite, themeStore: ThemeStore(), sessionStore: .sample(), connectionStore: ConnectionStore())
        try await settle { NSApp.modalWindow?.title == "Properties" }
        let window = try #require(NSApp.modalWindow)
        #expect(window.parent === parent)
        #expect(!window.isSheet && window.isMovable)
        #expect(window.styleMask.contains(.titled) && !window.styleMask.contains(.fullSizeContentView))
        #expect(!window.isMovableByWindowBackground)
        #expect(window.contentLayoutRect.height < window.frame.height)
        browser.sourceChanged()
        try await settle { closed && NSApp.modalWindow == nil && parent.isMovable }
        #expect(closed && NSApp.modalWindow == nil && parent.isMovable)
    }

    @Test func formIsModalAndTheMainQueueKeepsRunning() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }

        let host = FormWindowHost()
        host.parent = parent
        var closedByForm = false
        host.onClose = { closedByForm = true }
        host.present(route: .newGroup(parentGroupID: nil), theme: .graphite, themeStore: ThemeStore(),
                     sessionStore: .sample(), connectionStore: ConnectionStore())

        try await settle { NSApp.modalWindow != nil }
        #expect(NSApp.modalWindow?.title == "New group")
        #expect(parent.childWindows?.contains { $0 === NSApp.modalWindow } == true)
        #expect(!parent.isMovable, "the window under a form must not be draggable")

        var delivered = false
        DispatchQueue.main.async { delivered = true }
        try await settle { delivered }
        #expect(delivered, "the main queue stalled while the form was modal")

        host.dismiss()
        try await settle { NSApp.modalWindow == nil && parent.isMovable }
        #expect(NSApp.modalWindow == nil)
        #expect(parent.isMovable)
        #expect(!closedByForm, "an outside dismissal must not report itself as the user closing")
    }

    @Test func escapeEndsTheModalLoopAndClearsTheRoute() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }

        let host = FormWindowHost()
        host.parent = parent
        var closedByForm = false
        host.onClose = { closedByForm = true }
        host.present(route: .newGroup(parentGroupID: nil), theme: .graphite, themeStore: ThemeStore(),
                     sessionStore: .sample(), connectionStore: ConnectionStore())
        try await settle { NSApp.modalWindow != nil }

        // What Escape does. Nothing here updates SwiftUI, so this also shows the
        // loop ends without waiting for the route change to be applied.
        NSApp.modalWindow?.cancelOperation(nil)
        try await settle { NSApp.modalWindow == nil }
        #expect(NSApp.modalWindow == nil)
        #expect(closedByForm)
        #expect(parent.childWindows?.isEmpty ?? true)
    }

    /// Stands in for `FormWindowPresenter`: the route, and a sync that
    /// presents or dismisses for it, as an update of the presenter does.
    @MainActor private final class Presenter {
        let host = FormWindowHost()
        var route: AppState.Route?
        let themeStore = ThemeStore()
        let sessionStore = SessionStore.sample()
        let connectionStore = ConnectionStore()

        func sync() {
            guard let route else {
                host.dismiss()
                return
            }
            host.present(route: route, theme: .graphite, themeStore: themeStore,
                         sessionStore: sessionStore, connectionStore: connectionStore)
        }
    }

    /// Escape over Session settings closed the form and opened it again: closing
    /// it handed the keyboard back to the main window, SwiftUI updated the
    /// presenter right there, inside the close, and the route was still set.
    /// The second window was modal and no longer the host's, so nothing could
    /// close it.
    @Test func anUpdateDuringTheCloseDoesNotOpenTheFormAgain() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }

        let presenter = Presenter()
        presenter.host.parent = parent
        presenter.route = .sessionSettings(id: "staging-app")
        presenter.host.onClose = { presenter.route = nil }
        presenter.sync()
        try await settle { NSApp.modalWindow != nil }
        let form = try #require(NSApp.modalWindow)

        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: form, queue: nil
        ) { _ in
            MainActor.assumeIsolated { presenter.sync() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        form.cancelOperation(nil)
        try await settle { NSApp.modalWindow == nil }
        try await Task.sleep(for: .milliseconds(300))

        let open = NSApp.windows.filter { $0.isVisible && $0.title == "Session settings" }
        for window in open { AppModal.end(window); window.close() }
        #expect(open.isEmpty, "the form came back")
        #expect(NSApp.modalWindow == nil)
        #expect(presenter.route == nil)
    }

    /// How the Appearance window is made modal: SwiftUI creates that window, so
    /// the view inside it does the work.
    @Test func aSwiftUIWindowWithModalWhileOpenBlocksTheAppUntilItCloses() async throws {
        let main = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        main.orderFront(nil)
        defer { main.close() }

        var states: [Bool] = []
        let panel = testWindow(NSRect(x: 300, y: 300, width: 400, height: 300), [.titled, .closable])
        panel.contentView = NSHostingView(rootView: Color.clear.background(ModalWhileOpen { states.append($0) }))
        panel.makeKeyAndOrderFront(nil)

        try await settle { NSApp.modalWindow === panel }
        #expect(NSApp.modalWindow === panel)
        #expect(!main.isMovable)
        #expect(states == [true])

        panel.performClose(nil)
        try await settle { NSApp.modalWindow == nil && main.isMovable }
        #expect(NSApp.modalWindow == nil)
        #expect(main.isMovable)
        #expect(states == [true, false])
    }
}

@MainActor
struct WindowDraggingTests {
    /// Only the titlebar moves a window; the window's name in it must not get
    /// in the way of that.
    @Test func windowsMoveByTheirTitlebarOnly() async throws {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = NSHostingView(rootView: Color.clear.background(
            WindowConfigurator(theme: .graphite, toolbarHeight: 28, minSize: .zero, titlebarTitle: "Test")))
        window.orderFront(nil)
        defer { window.close() }

        for _ in 0..<40 where window.titlebarAccessoryViewControllers.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!window.isMovableByWindowBackground)
        let name = try #require(window.titlebarAccessoryViewControllers.first?.view)
        #expect(name.mouseDownCanMoveWindow)
    }
}
