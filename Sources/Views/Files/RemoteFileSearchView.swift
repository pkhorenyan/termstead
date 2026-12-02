import AppKit
import SwiftUI

struct RemoteFileSearchView: View {
    private struct Request: Identifiable {
        let id = UUID()
        let query: String
    }

    @Environment(\.theme) private var theme
    let browser: FileBrowser
    let root: String
    let onClose: () -> Void

    @FocusState private var fieldFocused: Bool
    @State private var query = ""
    @State private var request: Request?
    @State private var result: [RemoteFile] = []
    @State private var status = "Search this folder and its subfolders by name."

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("File or folder name", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit(start)
                if request != nil {
                    Button("Stop") {
                        request = nil
                        status = "Search stopped."
                    }
                } else {
                    Button("Search", action: start)
                        .disabled(trimmedQuery.isEmpty || browser.transferClient == nil)
                }
                Button(action: onClose) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Close Search")
                .accessibilityLabel("Close Search")
            }
            HStack(spacing: 6) {
                if request != nil { ProgressView().controlSize(.mini) }
                Text(status)
                Spacer()
                if !result.isEmpty { Text("\(result.count) found") }
            }
            .font(SBFont.ui(11))
            .foregroundStyle(theme.textMuted.color)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(result) { file in resultRow(file) }
                }
            }
        }
        .controlSize(.small)
        .onAppear { fieldFocused = true }
        .onExitCommand(perform: onClose)
        .task(id: request?.id) { [request] in
            guard !Task.isCancelled, let request else { return }
            await search(request)
        }
        .onChange(of: browser.transferClient != nil) { _, connected in
            guard !connected, request != nil else { return }
            request = nil
            status = "Connection lost."
        }
    }

    private func start() {
        guard !trimmedQuery.isEmpty, browser.transferClient != nil else { return }
        result = []
        status = "Searching…"
        request = Request(query: trimmedQuery)
    }

    private func search(_ active: Request) async {
        guard request?.id == active.id else { return }
        guard let source = browser.transferClient else {
            status = "Connection lost."
            request = nil
            return
        }
        do {
            let summary = try await RemoteFileSearch.run(query: active.query, from: root, using: source,
                                                         showHidden: browser.showHidden) { matches in
                if request?.id == active.id { result.append(contentsOf: matches) }
            }
            guard !Task.isCancelled, request?.id == active.id else { return }
            if summary.reachedLimit {
                status = "Result limit reached. Try a more specific name."
            } else if summary.skippedFolders > 0 {
                status = "Could not read \(summary.skippedFolders) folder(s)."
            } else {
                status = result.isEmpty ? "No matches." : "Search complete."
            }
        } catch {
            guard !Task.isCancelled, request?.id == active.id else { return }
            status = (error as? SFTPError)?.description ?? error.localizedDescription
        }
        request = nil
    }

    private func resultRow(_ file: RemoteFile) -> some View {
        Button {
            reveal(file)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: file.kind == .directory ? "folder" : file.kind == .symlink ? "arrow.up.right.square" : "doc")
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(SBFont.ui(12.5))
                        .foregroundStyle(theme.text.color)
                    Text(RemotePath.parent(of: file.path))
                        .font(SBFont.mono(10.5))
                        .foregroundStyle(theme.textMuted.color)
                }
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(file.path)
        .contextMenu {
            Button(file.kind == .directory ? "Open Folder" : "Go to Enclosing Folder") { reveal(file) }
            Button("Download to Downloads") { browser.download(file) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
    }

    private func reveal(_ file: RemoteFile) {
        onClose()
        Task { await browser.revealSearchResult(file) }
    }
}
