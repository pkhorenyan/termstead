import AppKit

/// Only an opaque, process-local reference goes on the system pasteboard.
@MainActor
final class RemoteSelection {
    static let type = NSPasteboard.PasteboardType("app.termstead.remote-files")
    private static let entries = NSMapTable<NSString, RemoteSelection>.strongToWeakObjects()
    weak var origin: FileBrowser?
    let files: [RemoteFile]
    let isCut: Bool
    private let revision: UUID
    private let change: Int

    private init(_ files: [RemoteFile], from browser: FileBrowser, cut: Bool) {
        self.files = files
        isCut = cut
        origin = browser
        revision = browser.sourceRevision
        change = browser.pasteboard.changeCount
    }

    var client: (any FileSource)? {
        guard let origin, !origin.stopped, origin.sourceRevision == revision else { return nil }
        return origin.transferClient
    }

    static func publish(_ files: [RemoteFile], from browser: FileBrowser, cut: Bool) -> RemoteSelection? {
        let board = browser.pasteboard
        let key = UUID().uuidString
        board.clearContents()
        guard board.setString(key, forType: type) else {
            _ = browser.addActivity(cut ? "Cut" : "Copy", state: .failed("Couldn’t write to the clipboard."))
            return nil
        }
        let selection = RemoteSelection(files, from: browser, cut: cut)
        entries.setObject(selection, forKey: key as NSString)
        return selection
    }

    static func read(_ board: NSPasteboard) -> RemoteSelection? {
        guard let key = board.string(forType: type), let entry = entries.object(forKey: key as NSString),
              entry.change == board.changeCount, entry.origin?.pasteboard.name == board.name else { return nil }
        return entry
    }
}

struct RemotePaste {
    let selection: RemoteSelection
    let folder: String
    let revision: UUID
    let move: Bool

    @MainActor func canCopyDirectly(to browser: FileBrowser) -> Bool {
        if selection.origin === browser { return true }
        guard !move, let source = selection.client as? S3Client,
              let target = browser.transferClient as? S3Client else { return false }
        return target.canCopyDirectly(from: source)
    }

    @MainActor func message(for browser: FileBrowser) -> String {
        let files = selection.files
        let reason = selection.origin === browser ? "This server doesn’t support direct copies." :
            "These items are on another connection."
        let count = files.count == 1 ? "1 item" : "\(files.count) items"
        let size: String
        if files.contains(where: { $0.kind == .directory }) {
            size = "including subfolders"
        } else {
            let total = files.reduce(Int64.zero) { total, file in
                let (sum, overflow) = total.addingReportingOverflow(max(0, file.size))
                return overflow ? Int64.max : sum
            }
            size = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        }
        return "\(reason) Copy \(count) (\(size)) to \(folder)? Data will pass through this Mac without saving a local copy."
    }
}
