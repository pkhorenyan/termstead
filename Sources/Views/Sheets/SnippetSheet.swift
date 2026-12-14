import AppKit
import SwiftUI

/// A new snippet, or one being changed: its name, the lines it types, and
/// whether Return follows them.
struct SnippetSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.closeForm) private var close
    @Environment(SnippetStore.self) private var snippets

    /// `nil` for a new one.
    var snippetID: UUID?

    @State private var name = ""
    @State private var text = ""
    @State private var pressReturn = true
    @State private var didLoad = false
    @FocusState private var textFocused: Bool

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: snippetID == nil ? "New snippet" : "Edit snippet",
                        subtitle: "Typed into the tab in front, line by line, as if you typed it.",
                        horizontalPadding: 24)

            VStack(alignment: .leading, spacing: 14) {
                FormField(label: "Name") {
                    SBTextField(text: $name, placeholder: "Restart nginx", font: SBFont.ui(13.5),
                                focusOnAppear: true)
                }
                FormField(label: "Commands") {
                    TextEditor(text: $text)
                        .font(SBFont.mono(13))
                        .foregroundStyle(theme.text.color)
                        .scrollContentBackground(.hidden)
                        .focused($textFocused)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .frame(height: 150)
                        .background(FieldBackground(theme: theme, focused: textFocused))
                }
                InsetNote(text: "Use {{name}} in place of a shell argument. Termstead asks for its value and quotes it for you.")
                Toggle(isOn: $pressReturn) {
                    Text("Press Return after the last line")
                        .font(SBFont.ui(13))
                        .foregroundStyle(theme.text.color)
                }
                .toggleStyle(.checkbox)
                .tint(theme.accent.color)
                InsetNote(text: pressReturn
                          ? "Every line runs, the last one included."
                          : "The last line is left on the prompt, to finish or change before running it.")
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                      horizontalPadding: 16, fontSize: 13.5))
                // No Return shortcut: Return is a new line in the commands.
                Button("Save", action: save)
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(PrimaryButtonStyle(theme: theme, height: 36,
                                                    horizontalPadding: 18, fontSize: 13.5))
                    .disabled(!canSave)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .overlay(alignment: .top) { Divider1(theme.border) }
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.chrome.color)
        .onAppear(perform: load)
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        guard let snippetID, let snippet = snippets.snippet(snippetID) else { return }
        name = snippet.name
        text = snippet.text
        pressReturn = snippet.pressReturn
    }

    private func save() {
        guard canSave else { return }
        var snippet = snippetID.flatMap(snippets.snippet) ?? Snippet(name: "", text: "")
        snippet.name = name.trimmingCharacters(in: .whitespaces)
        snippet.text = text
        snippet.pressReturn = pressReturn
        snippets.save(snippet)
        close()
    }
}

@MainActor
enum SnippetArgumentPrompt {
    static func present(in window: NSWindow, title: String, variables: [String],
                        destination: String, otherTerminals: Int,
                        onSend: @escaping ([String: String]) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        switch otherTerminals {
        case 0: alert.informativeText = "Send to \(destination)"
        case 1: alert.informativeText = "Send to \(destination) and 1 other terminal"
        default: alert.informativeText = "Send to \(destination) and \(otherTerminals) other terminals"
        }
        alert.addButton(withTitle: "Send")
        alert.addButton(withTitle: "Cancel")

        let grid = NSGridView(numberOfColumns: 1, rows: 0)
        grid.xPlacement = .fill
        grid.rowSpacing = 7
        let column = grid.column(at: 0)
        column.width = 300
        // The native focus ring extends beyond the field on all four sides.
        column.leadingPadding = 6
        column.trailingPadding = 6
        let fields = variables.map { name in
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = name
            grid.addRow(with: [label]).topPadding = 4
            let field = NSTextField(string: "")
            field.setAccessibilityLabel(name)
            grid.addRow(with: [field]).bottomPadding = 6
            return field
        }
        grid.frame.size = grid.fittingSize
        let visibleFields = 4
        if fields.count > visibleFields {
            // Fit whole label/field pairs at the system's control height.
            let rowHeight = (grid.frame.height + grid.rowSpacing) / CGFloat(fields.count)
            let height = CGFloat(visibleFields) * rowHeight - grid.rowSpacing
            let scroll = ArgumentScrollView(frame: NSRect(x: 0, y: 0, width: grid.frame.width + 20, height: height))
            scroll.rowHeight = rowHeight
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.documentView = grid
            alert.accessoryView = scroll
        } else {
            alert.accessoryView = grid
        }
        alert.window.initialFirstResponder = fields.first
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            onSend(Dictionary(uniqueKeysWithValues: zip(variables, fields.map(\.stringValue))))
        }
    }

    private final class ArgumentScrollView: NSScrollView {
        var rowHeight: CGFloat = 0

        override func scroll(_ clipView: NSClipView, to point: NSPoint) {
            guard let window, let event = NSApp.currentEvent, event.type == .keyDown,
                  event.keyCode == 48, rowHeight > 0 else {
                super.scroll(clipView, to: point)
                return
            }
            // Between fields, Tab briefly makes the alert itself first responder.
            // Ignore its scroll back to the first field while focus changes.
            guard window.firstResponder !== window else { return }
            // Shift-Tab can leave the label just outside the visible area.
            let y = (point.y / rowHeight).rounded() * rowHeight
            super.scroll(clipView, to: NSPoint(x: point.x, y: y))
        }
    }
}
