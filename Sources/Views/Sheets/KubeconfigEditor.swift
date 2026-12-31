import AppKit
import SwiftUI

struct KubeconfigPreview: View {
    @Environment(\.theme) private var theme
    @Binding var source: KubeconfigSource
    @Binding var file: String
    @Binding var pasted: String
    @Binding var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SegmentedPicker(options: KubeconfigSource.allCases, selection: $source,
                            label: \.rawValue, title: "Kubeconfig source")
            HStack {
                FormLabel("Kubeconfig")
                Spacer()
                if source == .file {
                    Button("Choose File…", action: chooseFile)
                        .buttonStyle(SecondaryButtonStyle(theme: theme))
                }
            }
            ConfigTextView(text: source == .file ? $file : $pasted, editable: source == .paste)
                .id(source)
                .disabled(!loaded)
                .opacity(loaded ? 1 : 0.6)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border.color))
            Text(source == .file ? "Use a self-contained kubeconfig with a token or embedded certificates."
                 : "Paste a self-contained kubeconfig. Termstead saves it in Keychain.")
                .font(SBFont.ui(12))
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private var loaded: Bool { source == .paste || !file.isEmpty }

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
            file = config
            error = nil
        } catch {
            self.error = "Could not read the selected file."
        }
    }
}

private struct ConfigTextView: NSViewRepresentable {
    @Environment(\.theme) private var theme
    @Binding var text: String
    let editable: Bool

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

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
        editor.allowsUndo = editable
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.setAccessibilityLabel("Kubeconfig YAML")
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let editor = scroll.documentView as! NSTextView
        editor.backgroundColor = theme.terminal.nsColor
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
        editor.isEditable = editable
        editor.isSelectable = editable || !text.isEmpty
        editor.insertionPointColor = color
    }
}
