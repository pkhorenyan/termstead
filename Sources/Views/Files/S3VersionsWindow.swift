import SwiftUI

struct S3VersionsWindow: View {
    private typealias Version = S3Client.Version
    let path: String
    let deletedOnly: Bool
    let browser: FileBrowser
    let theme: Theme
    @Environment(\.closeForm) private var dismiss
    @State private var opened: String?
    @State private var entries: [Version] = []
    @State private var cursor: S3Client.VersionCursor?
    @State private var visited = Set<S3Client.VersionCursor>()
    @State private var request = UUID()
    @State private var busy = true
    @State private var failure: String?
    @State private var confirming: Version?
    @State private var restoring: Version?
    @State private var hovered: Data?

    private var storage: S3Client? { browser.transferClient as? S3Client }
    private var listingDeleted: Bool { deletedOnly && opened == nil }
    private var location: String { opened ?? path }
    private var latest: Version? { entries.first(where: \.latest) }
    private var showsRestoreColumn: Bool {
        !browser.isReadOnly && latest != nil && entries.contains { !$0.latest && !$0.deleted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if opened != nil {
                    Button { opened = nil; refresh() } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 26, height: 26)))
                        .modifier(FileControlHover(help: "Back to Deleted Objects"))
                        .disabled(busy)
                }
                Image(systemName: listingDeleted ? "trash" : "clock.arrow.circlepath")
                    .font(.system(size: 20)).foregroundStyle(theme.accent.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(listingDeleted ? "Deleted objects in this folder and subfolders" : "Version history")
                        .font(SBFont.ui(15, .semibold))
                    Text(location).font(SBFont.mono(11.5)).foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1).truncationMode(.middle).help(location)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 26, height: 26)))
                    .modifier(FileControlHover(help: "Refresh")).disabled(busy)
            }
            .padding(.vertical, 14)
            Divider1(theme.border)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(entries) { entry in
                        if listingDeleted { deletedRow(entry) }
                        else { versionRow(entry) }
                    }
                    if cursor != nil, !busy {
                        Button("Load More") {
                            busy = true
                            request = UUID()
                        }
                        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 28, horizontalPadding: 14))
                        .padding(.vertical, 8)
                    }
                }
                .padding(.trailing, 12)
                .padding(.vertical, 8)
            }
            .id(location)
            .frame(height: 288)
            .background(ThinScroller(isDark: theme.isDark))
            .overlay {
                if entries.isEmpty && cursor == nil && !busy && failure == nil {
                    Text(listingDeleted ? "No deleted objects found." : "No versions found for this object.")
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Divider1(theme.border)
            HStack {
                Text(failure ?? footer)
                    .font(SBFont.ui(12)).foregroundStyle(theme.textSecondary.color)
                    .lineLimit(3).help(failure ?? footer)
                Spacer()
                Button("OK") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 30, horizontalPadding: 16, filled: true))
                    .keyboardShortcut(.cancelAction)
            }
            .frame(height: 64)
        }
        .padding(.horizontal, 18)
        .frame(width: 590)
        .font(SBFont.ui(13))
        .foregroundStyle(theme.text.color)
        .background(theme.chrome.color)
        .task(id: request) { await load() }
        .alert("Restore this version?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { version in
            Button("Cancel", role: .cancel) {}
            Button("Restore") {
                busy = true
                restoring = version
                request = UUID()
            }
        } message: { version in
            Text("Make the version from \(date(version)) current for \(location)? S3 will keep the existing versions.\n\nVersion ID  \(version.versionID)")
        }
    }

    private var footer: String {
        if restoring != nil { return "Restoring…" }
        if listingDeleted { return "Open an object to view its previous versions." }
        if entries.count == 1, latest?.versionID == "null" { return "Only the unversioned object is available." }
        return "Restore creates a new version and keeps the previous ones."
    }

    private func date(_ entry: Version) -> String {
        entry.modified.formatted(date: .abbreviated, time: .standard)
    }

    private func deletedRow(_ entry: Version) -> some View {
        Button {
            guard let storage, let folder = try? storage.resolve(path) else { return }
            let candidate = (storage.showsBuckets ? "/" + folder.bucket : "") + "/" + entry.key
            guard let target = try? storage.object(candidate), target.key.utf8.elementsEqual(entry.key.utf8) else {
                failure = "Termstead cannot open this S3 key."
                return
            }
            opened = candidate
            refresh()
        } label: {
            HStack {
                Image(systemName: "doc").foregroundStyle(theme.textSecondary.color)
                Text(entry.key).lineLimit(1).truncationMode(.middle).help(entry.key)
                Spacer()
                Text(date(entry)).foregroundStyle(theme.textSecondary.color)
                Image(systemName: "chevron.right").font(.caption)
            }
            .padding(10)
            .background(theme.accent.color.opacity(hovered == entry.id ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { inside in hovered = inside ? entry.id : nil }
    }

    private func versionRow(_ entry: Version) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(date(entry)).font(SBFont.ui(13, .medium))
                    if entry.deleted {
                        Text(entry.latest ? "Deleted" : "Delete marker")
                    } else {
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                        if entry.latest { Text("Current").foregroundStyle(theme.accent.color) }
                    }
                }
                if entry.versionID != "null" {
                    HStack(spacing: 4) {
                        Text(entry.versionID).font(SBFont.mono(11)).lineLimit(1)
                            .truncationMode(.middle).textSelection(.enabled).help(entry.versionID)
                        PropertyCopyButton(value: entry.versionID, label: "Copy Version ID", theme: theme)
                    }
                    .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: 0)
            if !entry.deleted {
                Button {
                    do {
                        guard let storage else { throw SFTPError.notReady }
                        browser.download(try storage.versionFile(entry, in: location))
                        dismiss()
                    } catch { failure = String(describing: error) }
                } label: { Image(systemName: "arrow.down.to.line") }
                .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 26, height: 26)))
                .modifier(FileControlHover(help: "Download to Downloads")).accessibilityLabel("Download to Downloads")
                .disabled(busy)
                if showsRestoreColumn {
                    Button("Restore…") { confirming = entry }
                        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 26, horizontalPadding: 10))
                        .disabled(busy || entry.latest)
                        .opacity(entry.latest ? 0 : 1)
                        .accessibilityHidden(entry.latest)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(theme.accent.color.opacity(entry.latest ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 7))
    }

    private func refresh() {
        busy = true
        entries = []
        cursor = nil
        visited = []
        request = UUID()
    }

    private func load() async {
        let token = request
        failure = nil
        defer { if token == request { busy = false; restoring = nil } }
        do {
            guard let storage else { throw SFTPError.notReady }
            if let restoring, let latest {
                try await storage.restore(restoring, at: location, current: latest)
                browser.refresh()
                cursor = nil
                visited = []
                entries = []
            }
            let page = try await storage.versions(at: location, deletedOnly: listingDeleted, after: cursor)
            guard !Task.isCancelled, token == request else { return }
            if let next = page.next, !visited.insert(next).inserted {
                cursor = nil
                throw SFTPError.failed("The server repeated a page. Refresh and retry.")
            }
            cursor = page.next
            var seen = Set(entries.map(\.id))
            entries.append(contentsOf: page.entries.filter { seen.insert($0.id).inserted })
            entries.sort {
                if $0.latest != $1.latest { return $0.latest }
                return $0.modified > $1.modified
            }
        } catch {
            guard !Task.isCancelled, token == request else { return }
            failure = (error as? SFTPError)?.description ?? error.localizedDescription
        }
    }
}
