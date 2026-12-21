import SwiftUI

struct PresignedLinkSheet: View {
    let browser: FileBrowser
    @Bindable var batch: PresignedLinks

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Copy Presigned URLs").font(.headline)
            if batch.reviewing {
                Text("Anyone with these \(batch.count) links can download the files for up to \(batch.lifetime.rawValue). The selection includes files in subfolders and any hidden files.")
                    .fixedSize(horizontal: false, vertical: true)
            } else if batch.includesFolders && !batch.approved {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking folders · \(batch.count) files found")
                }
            } else {
                ProgressView("Creating links · \(batch.completed) of \(batch.count)",
                             value: Double(batch.completed), total: Double(max(1, batch.count)))
            }
            HStack {
                Spacer()
                Button("Cancel") { browser.linkBatch = nil }.keyboardShortcut(.cancelAction)
                if batch.reviewing {
                    Button("Copy Links") { batch.approved = true }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 380)
        .task(id: batch.approved) { await batch.run(in: browser) }
    }
}
