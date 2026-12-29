import AppKit
import SwiftUI

struct KubeconfigEditor: View {
    @Environment(\.theme) private var theme
    @Binding var text: String
    @Binding var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                FormLabel("Kubeconfig")
                Spacer()
                Button("Choose File…", action: chooseFile)
                    .buttonStyle(SecondaryButtonStyle(theme: theme))
            }
            ConfigTextView(text: $text)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border.color))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Paste kubeconfig here…")
                            .font(SBFont.mono(12))
                            .foregroundStyle(theme.textFaint.color)
                            .padding(.leading, 34)
                            .padding(.top, 10)
                            .allowsHitTesting(false)
                    }
                }
            Text("Use a self-contained kubeconfig with a token or embedded certificates.")
                .font(SBFont.ui(12))
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kube")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard let config = String(data: data, encoding: .utf8) else {
                error = "Choose a UTF-8 kubeconfig file."
                return
            }
            text = config
            error = nil
        } catch {
            self.error = "Could not read the selected file."
        }
    }
}

private struct ConfigTextView: NSViewRepresentable {
    @Environment(\.theme) private var theme
    @Binding var text: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
            editor.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 406, height: 400))
        scroll.verticalScroller = SlimScroller()
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude))
        layout.addTextContainer(container)
        let editor = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize), textContainer: container)
        editor.drawsBackground = false
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        editor.delegate = context.coordinator
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.allowsUndo = true
        editor.textContainerInset = NSSize(width: 2, height: 10)
        editor.setAccessibilityLabel("Kubeconfig YAML")
        let ruler = ConfigLineNumbers(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = editor
        ruler.ruleThickness = 26
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let editor = scroll.documentView as! NSTextView
        context.coordinator.text = $text
        editor.backgroundColor = theme.terminal.nsColor
        editor.insertionPointColor = theme.accent.nsColor
        let font = SBFont.nsMono(12)
        let color = theme.text.nsColor
        if editor.string != text || editor.textColor != color || editor.font != font {
            editor.font = font
            editor.textColor = color
            editor.typingAttributes = [.font: font, .foregroundColor: color]
            if editor.string != text {
                editor.string = text
                editor.setSelectedRange(NSRange(location: 0, length: 0))
                editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
            }
            editor.setTextColor(color, range: NSRange(location: 0, length: (text as NSString).length))
            if let container = editor.textContainer { editor.layoutManager?.ensureLayout(for: container) }
        }
        scroll.backgroundColor = editor.backgroundColor
        (scroll.verticalScroller as? SlimScroller)?.updateKnobColor(
            theme.isDark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.25)
        )
        scroll.drawsBackground = true
        editor.needsDisplay = true
        if let ruler = scroll.verticalRulerView as? ConfigLineNumbers {
            ruler.numberColor = theme.textFaint.nsColor
            ruler.needsDisplay = true
        }
    }
}

private final class ConfigLineNumbers: NSRulerView {
    var numberColor = NSColor.secondaryLabelColor

    override func draw(_ dirtyRect: NSRect) {
        guard let editor = clientView as? NSTextView, let layout = editor.layoutManager else { return }
        editor.backgroundColor.setFill()
        bounds.fill()
        let source = editor.string as NSString
        let visible = editor.visibleRect
        let origin = editor.textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: SBFont.nsMono(11), .foregroundColor: numberColor
        ]
        var offset = 0
        var line = 1
        while offset <= source.length {
            let position: CGFloat
            if offset == source.length {
                position = layout.extraLineFragmentRect.minY
            } else {
                let glyph = layout.glyphIndexForCharacter(at: offset)
                position = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            }
            let y = position + origin.y - visible.minY
            if y > bounds.maxY { break }
            if y >= -20 {
                let label = String(line) as NSString
                let width = label.size(withAttributes: attributes).width
                label.draw(at: NSPoint(x: ruleThickness - width - 5, y: y), withAttributes: attributes)
            }
            if offset == source.length { break }
            let range = source.lineRange(for: NSRange(location: offset, length: 0))
            offset = NSMaxRange(range)
            if offset == source.length && !editor.string.hasSuffix("\n") { break }
            line += 1
        }
    }
}
