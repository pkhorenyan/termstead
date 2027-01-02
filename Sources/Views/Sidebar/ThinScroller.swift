import AppKit
import SwiftUI

/// Gives the scroll view it sits in a slim scroller that stays slim.
///
/// Two things made the system scroller loud in a 248pt sidebar. With a mouse
/// attached, or "Show scroll bars: Always", macOS uses the legacy style — a
/// 15pt bar with a track. And even the overlay style swells when the pointer
/// reaches it, growing a wider knob and a track. Neither can be switched off,
/// so this installs `SlimScroller`, which only ever draws a thin knob. SwiftUI
/// does not expose the scroller, so the `NSScrollView` behind the `ScrollView`
/// is reached from inside it, and the scroller is re-applied whenever the
/// system preference changes, since AppKit resets scroll views then.
struct ThinScroller: NSViewRepresentable {
    var isDark: Bool
    /// Keep the knob showing while the list overflows, instead of only while
    /// it scrolls. For short lists inside a form — the group picker — where
    /// nothing else says there is more below; the sidebar keeps the quiet
    /// overlay behaviour.
    var alwaysVisible = false
    var includesHorizontal = false

    func makeNSView(context: Context) -> Probe {
        Probe()
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.isDark = isDark
        view.alwaysVisible = alwaysVisible
        view.includesHorizontal = includesHorizontal
        view.apply()
    }

    final class Probe: NSView {
        var isDark = true
        var alwaysVisible = false
        var includesHorizontal = false
        private var observer: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            guard observer == nil else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // After AppKit has applied the new preference.
                    DispatchQueue.main.async { self?.apply() }
                }
            }
        }

        func apply() {
            guard let scroll = enclosingScrollView else { return }
            let scroller = scroll.verticalScroller as? SlimScroller ?? {
                let slim = SlimScroller()
                scroll.verticalScroller = slim
                return slim
            }()
            // The legacy style is the one that does not fade; `SlimScroller`
            // still draws it as a thin knob without a track.
            let style: NSScroller.Style = alwaysVisible ? .legacy : .overlay
            if scroll.scrollerStyle != style { scroll.scrollerStyle = style }
            scroll.autohidesScrollers = true
            let color = isDark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.25)
            scroller.updateKnobColor(color)
            if includesHorizontal {
                let horizontal = scroll.horizontalScroller as? HorizontalScroller ?? {
                    let slim = HorizontalScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 18))
                    scroll.horizontalScroller = slim
                    return slim
                }()
                horizontal.owner = scroll
                horizontal.updateKnobColor(color)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A scroller that is a thin rounded knob and nothing else: no track, and no
/// swelling when the pointer is over it.
class SlimScroller: NSScroller {
    /// What the always-visible (legacy) style takes beside the content while
    /// the bar shows: AppKit narrows the visible area by the scroller's width.
    /// The overlay style takes nothing and draws over the content instead.
    static var lane: CGFloat { scrollerWidth(for: .regular, scrollerStyle: .legacy) }
    static let knobWidth: CGFloat = 5
    static let edgeInset: CGFloat = 3

    var knobColor: NSColor = NSColor.white.withAlphaComponent(0.28)

    func updateKnobColor(_ color: NSColor) {
        guard knobColor != color else { return }
        knobColor = color
        needsDisplay = true
    }

    /// Required for a scroller subclass to be used in the overlay style.
    override class var isCompatibleWithOverlayScrollers: Bool {
        self == SlimScroller.self
    }

    /// Narrow even in the legacy style, which reserves its width beside the
    /// content rather than floating over it.
    override class func scrollerWidth(for controlSize: NSControl.ControlSize,
                                      scrollerStyle: NSScroller.Style) -> CGFloat {
        knobWidth + edgeInset * 2
    }

    /// The track the overlay style draws on hover — never.
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let slot = rect(for: .knob)
        let rect = bounds.width > bounds.height
            ? NSRect(x: slot.minX + 2, y: bounds.midY - Self.knobWidth / 2,
                     width: max(0, slot.width - 4), height: Self.knobWidth)
            : Self.knobRect(slot: slot, in: bounds)
        guard !rect.isEmpty else { return }
        knobColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: Self.knobWidth / 2, yRadius: Self.knobWidth / 2).fill()
    }

    /// The same width whatever width AppKit gives the scroller — it widens it
    /// on hover — pinned to the trailing edge.
    static func knobRect(slot: NSRect, in bounds: NSRect) -> NSRect {
        NSRect(x: bounds.maxX - knobWidth - edgeInset,
               y: slot.minY + 2,
               width: knobWidth,
               height: max(0, slot.height - 4))
    }
}

// Keep the slim visual knob but let the entire horizontal lane receive drags.
private final class HorizontalScroller: SlimScroller {
    weak var owner: NSScrollView?
    private var grabOffset: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // AppKit draws a separate tile where the two legacy lanes meet.
        // Match its frame after layout, including when a second lane appears.
        guard let scroll = owner, scroll.scrollerStyle == .legacy,
              let vertical = scroll.verticalScroller, !vertical.isHidden else { return }
        let corner = NSRect(x: vertical.frame.minX, y: frame.minY,
                            width: vertical.frame.width, height: frame.height)
        guard !corner.isEmpty else { return }
        scroll.subviews.first { $0.frame == corner && !($0 is NSScroller) }?.isHidden = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, bounds.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize,
                                      scrollerStyle: NSScroller.Style) -> CGFloat {
        18
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let knob = rect(for: .knob)
        grabOffset = (knob.minX...knob.maxX).contains(x) ? x - knob.minX : knob.width / 2
        mouseDragged(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let scroll = owner, let document = scroll.documentView else { return }
        let track = bounds
        let travel = track.width - rect(for: .knob).width
        guard travel > 0 else { return }
        let x = convert(event.locationInWindow, from: nil).x - grabOffset - track.minX
        let fraction = min(1, max(0, x / travel))
        let clip = scroll.contentView
        let limit = max(0, document.frame.width - clip.bounds.width)
        clip.scroll(to: NSPoint(x: fraction * limit, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
    }
}
