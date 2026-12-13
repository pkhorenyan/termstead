import AppKit
import SwiftUI

/// Find in terminal output and scrollback (⌘F).
///
/// SwiftTerm ships a find bar of its own; this one exists because that one
/// takes its colours from AppKit rather than the theme.
struct FindBar: View {
    @Environment(AppState.self) private var appState
    @Environment(ConnectionStore.self) private var connectionStore
    var theme: Theme
    var terminal: SSHTerminalView

    @FocusState private var fieldFocused: Bool
    @State private var countResult: CountResult?

    private struct CountResult {
        var preview: Preview
        var label: String
    }

    private struct CountRequest: Equatable {
        var preview: Preview
        var step: Int
    }

    private struct Preview: Equatable {
        var query: String
        var caseSensitive: Bool
        var targets: [UUID]
    }

    private var preview: Preview {
        Preview(query: appState.findQuery, caseSensitive: appState.findCaseSensitive,
                targets: connectionStore.terminalSearchTargets.map(\.id))
    }

    private var scopeLabel: String {
        let count = connectionStore.terminalSearchTargets.count
        return count > 1 ? "Find in \(count) terminals" : "Find"
    }

    private var resultLabel: String? {
        if appState.findStatus == .notFound { return "Not found" }
        guard let countResult, countResult.preview == preview else { return nil }
        return countResult.label
    }

    private var resultHelp: String {
        let targets = preview.targets.count
        if targets > 1, case .found(let count) = appState.findStatus {
            return "\(resultLabel ?? "Find") · \(count)/\(targets) terminals"
        }
        return resultLabel ?? scopeLabel
    }

    private var displayedResult: String {
        let targets = preview.targets.count
        if targets > 1, case .found(let count) = appState.findStatus {
            return resultLabel.map { "\(count)/\(targets) · \($0)" } ?? "\(count)/\(targets) terminals"
        }
        return resultLabel ?? ""
    }

    var body: some View {
        @Bindable var appState = appState

        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.textMuted.color)
                .padding(.leading, 8)

            TextField("", text: $appState.findQuery,
                      prompt: Text(scopeLabel).foregroundStyle(theme.textFaint.color))
                .textFieldStyle(.plain)
                .font(SBFont.ui(13))
                .foregroundStyle(theme.text.color)
                .frame(minWidth: 42, idealWidth: 150, maxWidth: 170)
                .focused($fieldFocused)
                .onSubmit {
                    // Return searches up, ⇧Return down; `onSubmit` carries no
                    // event, so the modifier is read from the current one.
                    let down = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                    find(upward: !down)
                    fieldFocused = true
                }
                .onExitCommand { close() }
                .onChange(of: appState.findQuery) { appState.clearFindResults() }
                .accessibilityLabel(scopeLabel)

            Color.clear
                .frame(minWidth: 28, idealWidth: 96, maxWidth: 96)
                .frame(height: 22)
                .overlay(alignment: .trailing) {
                    Text(displayedResult)
                        .font(SBFont.ui(12).monospacedDigit())
                        .foregroundStyle((appState.findStatus == .notFound ? theme.ansiRed : theme.textMuted).color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(resultHelp)
                .help(resultHelp)

            Button {
                appState.findCaseSensitive.toggle()
                appState.clearFindResults()
            } label: {
                Text("Aa")
                    .font(SBFont.ui(12, .semibold))
                    .foregroundStyle((appState.findCaseSensitive ? theme.onAccent : theme.textSecondary).color)
                    .frame(width: 26, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(appState.findCaseSensitive ? theme.accent.color : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help("Match case")
            .accessibilityLabel("Match case")
            .accessibilityAddTraits(appState.findCaseSensitive ? .isSelected : [])

            iconButton("chevron.up", help: "Find next — older output (Return, ⌘G)") {
                find(upward: true)
            }
            iconButton("chevron.down", help: "Find previous — newer output (⇧Return, ⇧⌘G)") {
                find(upward: false)
            }
            iconButton("xmark", help: "Close (Esc)") { close() }
                .padding(.trailing, 4)
        }
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(theme.elevated.color)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(theme.borderStrong.color, lineWidth: 1)
        )
        .task(id: appState.findFocusToken) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            fieldFocused = true
        }
        .task(id: CountRequest(preview: preview, step: appState.findStep)) {
            let request = preview
            guard !request.query.isEmpty else { countResult = nil; return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            var revisions: [Int]?
            while !Task.isCancelled {
                let views = connectionStore.terminalSearchTargets.map(\.terminalView)
                let currentRevisions = views.map(\.searchBufferRevision)
                if revisions != currentRevisions {
                    var total = 0
                    var current: Int?
                    var complete = true
                    for view in views {
                        guard let count = await view.searchMatchCount(request.query, caseSensitive: request.caseSensitive) else {
                            complete = false
                            break
                        }
                        total += count.total
                        if views.count == 1 { current = count.current }
                    }
                    guard !Task.isCancelled else { return }
                    if complete, views.map(\.searchBufferRevision) == currentRevisions {
                        revisions = currentRevisions
                        let label = if let current { "\(current) of \(total)" }
                            else { total == 1 ? "1 match" : "\(total) matches" }
                        countResult = CountResult(preview: request, label: label)
                    }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .task(id: preview) {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled, appState.isFindOpen, appState.findStatus == .idle else { return }
            appState.previewFind(in: connectionStore.terminalSearchTargets.map(\.terminalView))
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(theme.textSecondary.color)
        }
        .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 22, height: 24)))
        .help(help)
        .accessibilityLabel(help)
    }

    private func find(upward: Bool) {
        appState.find(in: connectionStore.terminalSearchTargets.map(\.terminalView), upward: upward)
    }

    private func close() {
        appState.closeFind()
        terminal.window?.makeFirstResponder(terminal)
    }
}
