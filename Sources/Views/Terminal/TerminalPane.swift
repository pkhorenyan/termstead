import AppKit
import SwiftTerm
import SwiftUI

/// Shows the active connection's terminal.
///
/// The container is SwiftUI's; the terminal view inside it belongs to the
/// `Connection` and outlives it. Switching tabs swaps which terminal view is
/// mounted rather than creating a new one, so scrollback and the running process
/// are untouched.
struct TerminalPane: NSViewRepresentable {
    var connection: Connection
    var theme: Theme
    var font: NSFont
    var copyOnSelect: Bool
    var cursorShape: ThemeStore.CursorShape
    var cursorBlinks: Bool
    var rightClickPastes: Bool
    var scrollWithArrowKeys: Bool
    var confirmMultilinePaste: Bool
    var bell: ThemeStore.BellMode
    var optionAsMeta: Bool
    var highlighting: KeywordHighlighter.Mode
    var scrollbackLines: Int
    var onStopConfirmingPaste: () -> Void
    var receivesBroadcast = false
    /// This pane has the focus: its terminal takes the keyboard when it is
    /// mounted or the focus comes to the pane. The other panes' terminals
    /// leave it where it is.
    var takesFocus = true
    /// The terminal took the keyboard — a click into it — so its pane is
    /// the focused one now.
    var onFocus: () -> Void = {}

    /// Space between the canvas edge and the first column, as in the mockup's
    /// transcript.
    private static let inset = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 4)

    func makeNSView(context: Context) -> Container {
        Container()
    }

    func updateNSView(_ container: Container, context: Context) {
        container.inset = Self.inset
        container.layer?.backgroundColor = theme.terminal.nsColor.cgColor
        let terminal = connection.terminalView
        TerminalStyle.apply(theme: theme, font: font, to: terminal)
        terminal.copyOnSelect = copyOnSelect
        terminal.applyCursor(shape: cursorShape, blinks: cursorBlinks)
        terminal.caretViewTracksFocus = !receivesBroadcast
        terminal.rightClickPastes = rightClickPastes
        terminal.scrollWithArrowKeys = scrollWithArrowKeys
        terminal.confirmMultilinePaste = confirmMultilinePaste
        terminal.bellMode = bell
        terminal.optionAsMetaKey = optionAsMeta
        terminal.highlightMode = highlighting
        terminal.scrollbackLines = scrollbackLines
        terminal.onStopConfirmingPaste = onStopConfirmingPaste
        container.onFocus = onFocus
        let gainsFocus = takesFocus && !container.takesFocus
        container.takesFocus = takesFocus
        container.mount(terminal)
        if gainsFocus { container.focusTerminal() }
    }

    final class Container: NSView {
        var inset = NSEdgeInsets()
        private weak var mounted: NSView?
        /// Sits over the terminal's scroll bar; see `ScrollerShield`.
        private let shield = ScrollerShield()
        var takesFocus = false
        var onFocus: () -> Void = {}
        private var focusObservation: NSKeyValueObservation?
        private var clickMonitor: Any?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            addSubview(shield)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        /// A tab's terminal view outlives any one pane: moved to another pane
        /// it is added there, which takes it out of here, and this container
        /// must then leave it alone — removing it, or sizing it in `layout`,
        /// would pull it out of, or fight, the pane it now belongs to.
        private var holdsMounted: Bool { mounted?.superview === self }
        private var keyboardView: NSView? { (mounted as? VNCViewport)?.desktopView ?? mounted }

        /// Switching layouts, SwiftUI mounts the terminals in the new panes
        /// and then updates the old ones once more — with the new state —
        /// before removing them. The old panes took the terminals back, or
        /// took the new panes' ones, and carried them out of the window.
        /// So a view taken from here is never taken back on an update, and
        /// a container entering the window reclaims its own (see
        /// `viewDidMoveToWindow`): the panes that stay have the last word.
        func mount(_ view: NSView) {
            guard mounted !== view else { return }
            if holdsMounted { mounted?.removeFromSuperview() }
            addSubview(view, positioned: .below, relativeTo: shield)
            mounted = view
            lastGridSize = nil
            shield.scroller = view.subviews.compactMap { $0 as? NSScroller }.first
            needsLayout = true
            // A tab brought to the front takes the keyboard, the way Terminal's
            // do — in the focused pane only, or the panes would take turns.
            if takesFocus { focusTerminal() }
        }

        func focusTerminal() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.holdsMounted, let view = self.keyboardView, let window = view.window,
                      window.firstResponder !== view else { return }
                window.makeFirstResponder(view)
            }
        }

        /// A click into the terminal gives its pane the focus and the
        /// terminal the keyboard. SwiftTerm's `mouseDown` takes neither, and
        /// it is `public`, not `open`: a click into another pane's terminal
        /// changed nothing. So the click is seen on its way in, here.
        private func claim(_ event: NSEvent) {
            guard let window, event.window === window, holdsMounted, let view = mounted,
                  view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return }
            // Only what lands on the terminal itself (or its scroll bar): the
            // find bar lies over it, and its field must keep its own clicks.
            let root = window.contentView?.superview ?? window.contentView
            let hit = root.flatMap { $0.hitTest($0.convert(event.locationInWindow, from: nil)) }
            paneLog.debug("click in terminal \(ObjectIdentifier(view).hashValue % 10000, privacy: .public): hit \(hit.map { String(describing: type(of: $0)) } ?? "nil", privacy: .public), claims \(hit.map { $0 === view || $0.isDescendant(of: self) } ?? false, privacy: .public)")
            guard let hit, hit === view || hit.isDescendant(of: self) else { return }
            onFocus()
            if let terminal = view as? SwiftTerm.TerminalView, terminal.isSearchOverviewEvent(event) { return }
            if let keyboardView, window.firstResponder !== keyboardView { window.makeFirstResponder(keyboardView) }
        }

        /// The terminal taking the keyboard any other way — the Tab key, a
        /// form closing — focuses the pane too. SwiftTerm's
        /// `becomeFirstResponder` is not `open` either, so the window is
        /// watched instead of the view.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let mounted, !holdsMounted {
                addSubview(mounted, positioned: .below, relativeTo: shield)
                shield.scroller = mounted.subviews.compactMap { $0 as? NSScroller }.first
                needsLayout = true
            }
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            clickMonitor = nil
            if window != nil {
                clickMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
                ) { [weak self] event in
                    MainActor.assumeIsolated { self?.claim(event) }
                    return event
                }
            }
            // SwiftUI may mount the terminal before this view is in a window,
            // and the keyboard asked for then was never given.
            if takesFocus, window != nil { focusTerminal() }
            focusObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    guard let self, self.holdsMounted, let view = self.keyboardView,
                          window.firstResponder === view else { return }
                    paneLog.debug("terminal \(ObjectIdentifier(view).hashValue % 10000, privacy: .public) took the keyboard")
                    self.onFocus()
                }
            }
        }

        /// The canvas follows every drag movement so its scroller stays at
        /// the viewport's edge. The terminal grid follows at most every
        /// `resizeInterval`, then lands on the final size. A column change reflows
        /// the whole scrollback: 57 ms a column with 10k lines (Debug), and a
        /// drag changes the width on nearly every mouse move.
        static let resizeInterval: TimeInterval = 0.1
        private var lastResize = Date.distantPast
        private var lastGridSize: NSSize?
        private var trailingResize = false

        override func layout() {
            super.layout()
            guard holdsMounted, let mounted else { return }
            let target = NSRect(x: inset.left, y: inset.bottom,
                                width: max(0, bounds.width - inset.left - inset.right),
                                height: max(0, bounds.height - inset.top - inset.bottom))
            mounted.setFrameOrigin(target.origin)
            if let terminal = mounted as? SwiftTerm.TerminalView {
                let gridChanged = lastGridSize != target.size
                let deferGrid = gridChanged && lastGridSize != nil && isInteractiveResize &&
                    Date().timeIntervalSince(lastResize) < Self.resizeInterval
                terminal.setFrameSize(target.size, resizeTerminal: !deferGrid)
                if deferGrid {
                    scheduleTrailingResize()
                } else if gridChanged {
                    lastResize = Date()
                    lastGridSize = target.size
                }
            } else {
                mounted.frame = target
            }
            mounted.layoutSubtreeIfNeeded()
            if let scroller = shield.scroller {
                shield.frame = mounted.convert(scroller.frame, to: self)
                window?.invalidateCursorRects(for: shield)
            }
        }

        private var isInteractiveResize: Bool { interactiveResize(self) }
        /// Replaceable so a test can play a drag without a mouse.
        var interactiveResize: (NSView) -> Bool = { view in
            view.window?.inLiveResize == true || NSEvent.pressedMouseButtons & 1 != 0
        }

        private func scheduleTrailingResize() {
            guard !trailingResize else { return }
            trailingResize = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.resizeInterval) { [weak self] in
                MainActor.assumeIsolated {
                    self?.trailingResize = false
                    self?.needsLayout = true
                }
            }
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            needsLayout = true
        }

        /// The shield, for tests.
        var scrollerShield: ScrollerShield { shield }
    }
}

/// Theme and font for a terminal view. Applied only when something changed:
/// installing a palette makes SwiftTerm repaint every cell.
@MainActor
enum TerminalStyle {
    static func apply(theme: Theme, font: NSFont, to view: SSHTerminalView) {
        // The feature settings too: turning ligatures off keeps the name and size.
        let features = font.fontDescriptor.object(forKey: .featureSettings) == nil ? "liga" : "noliga"
        let key = "\(theme.id)|\(font.fontName)|\(font.pointSize)|\(features)"
        guard view.appliedStyle != key else { return }
        view.appliedStyle = key

        view.nativeBackgroundColor = theme.terminal.nsColor
        // SwiftTerm sets its layer's background only during setup. It must
        // follow theme changes too, including the space under a selection.
        view.layer?.backgroundColor = theme.terminal.nsColor.cgColor
        view.nativeForegroundColor = theme.ansiText.nsColor
        view.caretColor = theme.accent.nsColor
        view.selectionStyle = .init(fill: theme.terminalSelection.nsColor,
                                    text: theme.onTerminalSelection?.nsColor)
        view.matchStyle = .init(fill: theme.findMatch.nsColor, text: theme.onFindMatch.nsColor)
        view.searchHighlightBackgroundColor = theme.terminal.mix(theme.findMatch, 0.8).nsColor
        view.searchHighlightForegroundColor = theme.onFindMatch.nsColor
        view.searchOverviewColor = theme.findMatch.nsColor
        view.installColors(theme.terminalPalette.map(\.terminalColor))
        // SwiftTerm's font setter clears the selection, so a theme change
        // that set the same font again dropped a find match off the screen.
        if view.font != font { view.font = font }
    }
}

private extension RGB {
    var terminalColor: SwiftTerm.Color {
        func channel(_ value: Double) -> UInt16 { UInt16((min(max(value, 0), 1) * 65535).rounded()) }
        return SwiftTerm.Color(red: channel(r), green: channel(g), blue: channel(b))
    }
}

/// An arrow over the terminal's scroll bar.
///
/// SwiftTerm claims its whole view for the text cursor — `resetCursorRects`
/// and `cursorUpdate` both set the I-beam, and neither can be overridden from
/// outside the package — and its scroll bar is a private subview inside that
/// view, so the I-beam showed over the scroll bar too. This view lies on top of
/// the scroll bar, shows the arrow, and hands every mouse event to the scroll
/// bar underneath (or, for the wheel, to the terminal), so scrolling behaves
/// exactly as before.
final class ScrollerShield: NSView {
    weak var scroller: NSScroller?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        scroller == nil ? nil : super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // NSScroller runs its own tracking loop inside `mouseDown`, so the press
    // is all it needs.
    override func mouseDown(with event: NSEvent) { scroller?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { scroller?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { scroller?.mouseUp(with: event) }
    override func scrollWheel(with event: NSEvent) {
        (scroller?.superview ?? nextResponder)?.scrollWheel(with: event)
    }
    override func rightMouseDown(with event: NSEvent) {
        scroller?.superview?.rightMouseDown(with: event)
    }
}
