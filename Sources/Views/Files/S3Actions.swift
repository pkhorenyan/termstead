import SwiftUI

struct NewBucketSheet: View {
    let browser: FileBrowser
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var region: String
    @State private var creating = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    init(browser: FileBrowser) {
        self.browser = browser
        _region = State(initialValue: (browser.client as? S3Client)?.signer.options.region ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("New Bucket", systemImage: "externaldrive.badge.plus").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Bucket name")
                    TextField("my-bucket", text: $name)
                        .focused($focused)
                        .accessibilityLabel("Bucket name")
                }
                GridRow {
                    Text("Region")
                    TextField("Region", text: $region)
                }
            }
            .disabled(creating)
            Text("Use 3–63 lowercase letters, digits, dots or hyphens. Choose a region supported by this endpoint.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failure {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if creating { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(creating)
                Button("Create") { creating = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating || !S3Client.validNewBucket(name) || !S3Options(region: region).valid ||
                              browser.transferClient == nil)
            }
        }
        .padding(22)
        .frame(width: 400)
        .interactiveDismissDisabled(creating)
        .onAppear { focused = true }
        .task(id: creating) {
            guard creating else { return }
            defer { creating = false }
            let revision = browser.sourceRevision
            do {
                guard browser.atBucketList, let storage = browser.transferClient as? S3Client else {
                    throw SFTPError.notReady
                }
                try await storage.createBucket(named: name, region: region)
                guard revision == browser.sourceRevision, !Task.isCancelled else { return }
                if browser.atBucketList {
                    await browser.load("/")
                    if let bucket = browser.files.first(where: { $0.name == name }) { browser.select(bucket) }
                }
                dismiss()
            } catch {
                failure = (error as? SFTPError)?.description ?? error.localizedDescription
            }
        }
    }
}

struct S3DeletionSheet: View {
    let browser: FileBrowser
    let request: S3Deletion
    @Environment(\.dismiss) private var dismiss
    @State private var approved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete from S3").font(.headline)
            Text(request.location).font(.system(.body, design: .monospaced))
                .lineLimit(2).truncationMode(.middle).help(request.location)
            switch request.phase {
            case .scanning:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking subfolders · \(request.count) objects found")
                }
            case .review:
                if request.files.count > 1 {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(request.files) { file in
                                Label(file.name, systemImage: file.kind == .directory ? "folder" : "doc")
                                    .lineLimit(1).truncationMode(.middle).help(file.path)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: min(CGFloat(request.files.count) * 22, 100))
                }
                Text(request.count == 1 ? "Delete 1 object?" : "Delete \(request.count) objects?")
                    .font(.headline)
                if request.markers > 0 {
                    Text("Files  \(request.count - request.markers)     Folder markers  \(request.markers)")
                        .foregroundStyle(.secondary)
                }
                Text("This includes hidden files and all subfolders. Termstead can’t undo this action.")
                    .fixedSize(horizontal: false, vertical: true)
            case .deleting, .finished:
                ProgressView("Deleted \(request.removed) of \(request.count)",
                             value: Double(request.removed), total: Double(request.count))
            case .failed(let reason):
                Text(reason).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                switch request.phase {
                case .scanning, .review:
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    if request.phase == .review {
                        Button("Delete", role: .destructive) { approved = true }.disabled(approved)
                    }
                case .deleting, .finished:
                    Button(request.stopping ? "Stopping…" : "Stop") { request.stop() }
                        .disabled(request.stopping || request.phase == .finished)
                case .failed:
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 400)
        .interactiveDismissDisabled()
        .task(id: approved) {
            if approved {
                await request.confirm(in: browser)
                if request.phase == .finished { dismiss() }
            } else {
                await request.prepare(in: browser)
            }
        }
    }
}

struct S3PropertyRows: View {
    let file: RemoteFile
    let storage: S3Client
    let theme: Theme
    @State private var details: S3Client.Properties?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let details {
                if let type = details.contentType { row("Content-Type", type) }
                if let value = details.storageClass { row("Storage Class", value) }
                if let value = details.encryption { row("Encryption", value) }
                if let version = details.versionID { row("Version ID", version, copyable: true) }
                if !details.metadata.isEmpty {
                    Divider1(theme.border)
                    Text("Metadata").font(SBFont.ui(12.5, .semibold))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(details.metadata.keys.sorted(), id: \.self) { key in
                                row(key, details.metadata[key] ?? "", copyable: true)
                            }
                        }
                        .padding(.trailing, SlimScroller.lane)
                        .background(ThinScroller(isDark: theme.isDark))
                    }
                    // Put the scroller in the form margin, outside the copy column.
                    .padding(.trailing, -SlimScroller.lane)
                    .frame(height: min(CGFloat(details.metadata.count) * 32, 128))
                }
            } else if let failure {
                Text(failure).font(SBFont.ui(12)).foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading object details…").foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .task(id: file.path) {
            do {
                details = try await storage.properties(for: file)
            } catch {
                if !Task.isCancelled {
                    failure = (error as? SFTPError)?.description ?? "Unable to load additional properties."
                }
            }
        }
    }

    private func row(_ label: String, _ value: String, copyable: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(SBFont.ui(12.5))
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 80, alignment: .leading)
                .lineLimit(1).help(label)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle).help(value)
                .frame(maxWidth: .infinity, alignment: .leading)
            if copyable { PropertyCopyButton(value: value, label: "Copy " + label, theme: theme) }
        }
    }
}
