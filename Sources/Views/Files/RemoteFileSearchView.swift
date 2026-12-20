import AppKit
import SwiftUI

struct RemoteFileSearchView: View {
    struct Request: Identifiable {
        let id = UUID()
        let root: String
        let query: String
        let showHidden: Bool
    }

    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    let browser: FileBrowser
    let request: Request
    let onBack: () -> Void
    let onReveal: (RemoteFile) -> Void

    @State private var isSearching = true
    @State private var results: [RemoteFile] = []
    @State private var status = "Searching this folder and its subfolders…"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button("Current Folder", action: onBack)
                    .help("Return to the filtered folder")
                Spacer()
                if isSearching {
                    Button("Stop") { finish("Search stopped.") }
                }
            }
            HStack(spacing: 6) {
                if isSearching { ProgressView().controlSize(.mini) }
                Text(status)
                Spacer(minLength: 0)
                if !results.isEmpty {
                    Text("\(results.count) found").fixedSize()
                }
            }
            .font(SBFont.ui(11))
            .foregroundStyle(theme.textMuted.color)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { resultRow($0) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .controlSize(.small)
        .task(id: isSearching) {
            if isSearching { await search() }
        }
        .onChange(of: browser.transferClient != nil) { _, connected in
            if !connected && isSearching { finish("Connection lost.") }
        }
    }

    private func search() async {
        guard !Task.isCancelled else { return }
        guard let source = browser.transferClient else {
            finish("Connection lost.")
            return
        }
        do {
            let summary = try await RemoteFileSearch.run(query: request.query, from: request.root, using: source,
                                                         showHidden: request.showHidden) { matches in
                if isSearching && !Task.isCancelled { results.append(contentsOf: matches) }
            }
            guard isSearching, !Task.isCancelled else { return }
            if summary.reachedLimit {
                finish("Result limit reached. Try a more specific name.")
            } else if summary.skippedFolders > 0 {
                finish("Could not read \(summary.skippedFolders) folder(s).")
            } else {
                finish(results.isEmpty ? "No matches." : "Search complete.")
            }
        } catch {
            guard isSearching, !Task.isCancelled else { return }
            finish((error as? SFTPError)?.description ?? error.localizedDescription)
        }
    }

    private func finish(_ message: String) {
        status = message
        isSearching = false
    }

    private func resultRow(_ file: RemoteFile) -> some View {
        Button {
            onReveal(file)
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
            Button(file.kind == .directory ? "Open Folder" : "Go to Enclosing Folder") { onReveal(file) }
            Button(browser.isLocal ? "Copy to Downloads" : "Download to Downloads") {
                browser.downloadToDownloads([file], refresh: appState.localFiles)
            }
                .disabled(browser.transferClient == nil)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
    }
}
