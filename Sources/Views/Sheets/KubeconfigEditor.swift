import AppKit
import SwiftUI

struct KubeconfigPreview: View {
    @Environment(\.theme) private var theme
    @Binding var source: KubeconfigSource
    @Binding var file: String
    @Binding var fileName: String?
    @Binding var pasted: String
    @Binding var error: String?
    @Binding var readingFile: Bool
    @State private var fileTask: Task<Void, Never>?
    let requiresConfig: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SegmentedPicker(options: KubeconfigSource.allCases, selection: $source,
                            label: \.rawValue, title: "Kubeconfig source")
            if source == .file {
                HStack {
                    Label(fileName ?? (file.isEmpty ? "No file selected" : "Saved kubeconfig"),
                          systemImage: "doc.text")
                        .font(SBFont.ui(13))
                        .foregroundStyle(file.isEmpty ? theme.textSecondary.color : theme.text.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(fileName ?? "")
                    Spacer()
                    if readingFile { ProgressView().controlSize(.small) }
                    Button("Choose File…", action: chooseFile)
                        .disabled(readingFile)
                        .buttonStyle(SecondaryButtonStyle(theme: theme))
                }
            } else {
                FormLabel("Kubeconfig")
                ConfigTextView(text: $pasted)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border.color))
            }
            if let error = error ?? missingConfig {
                Text(error)
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.ansiRed.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(source == .file ? "Use a self-contained kubeconfig with a token or embedded certificates."
                     : "Paste a self-contained kubeconfig. Termstead saves it in Keychain.")
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.textSecondary.color)
            }
            if source == .file { Spacer() }
        }
        .onDisappear { cancelRead() }
        .onChange(of: source) { cancelRead() }
    }

    private func cancelRead() {
        fileTask?.cancel()
        fileTask = nil
        readingFile = false
    }

    private var missingConfig: String? {
        guard requiresConfig else { return nil }
        return source == .file ? "Choose a kubeconfig file." : "Paste a kubeconfig."
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kube")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A failed import must never leave the old cluster ready to connect.
        file = ""
        fileName = nil
        readingFile = true
        error = nil
        fileTask = Task {
            do {
                let text = try await BlockingWork.run { try Self.readFile(url) }
                guard !Task.isCancelled else { return }
                file = text
                fileName = url.lastPathComponent
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? KubernetesError)?.localizedDescription ?? "Could not read the selected file."
            }
            readingFile = false
            fileTask = nil
        }
    }

    nonisolated static func readFile(_ url: URL) throws -> String {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        let limit = KubernetesClient.kubeconfigLimit
        guard info.st_size <= limit else { throw KubernetesError.tooLarge }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw KubernetesError.tooLarge }
        }
        guard let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KubernetesError.invalidConfig
        }
        return text
    }
}

private struct ConfigTextView: NSViewRepresentable {
    @Environment(\.theme) private var theme
    @Binding var text: String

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
        editor.allowsUndo = true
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
        editor.insertionPointColor = color
    }
}
