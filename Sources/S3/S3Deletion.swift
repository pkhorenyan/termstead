import Foundation
import Observation

/// Keep the reviewed keys and their ETags. Never enumerate the prefix again
/// during deletion, as new files may have arrived after confirmation.
@MainActor @Observable
final class S3Deletion: Identifiable {
    enum Phase: Equatable {
        case scanning, review, deleting, finished, failed(String)
    }

    let files: [RemoteFile]
    let location: String
    private let revision: UUID
    private let directory: String?
    private(set) var phase: Phase = .scanning
    private(set) var count = 0
    private(set) var markers = 0
    private(set) var removed = 0
    private(set) var stopping = false
    @ObservationIgnored private var objects: [S3Client.StoredObject] = []

    init(files: [RemoteFile], browser: FileBrowser) {
        self.files = files
        directory = browser.path
        revision = browser.sourceRevision
        if files.count == 1, let file = files.first {
            location = browser.s3URI(file) ?? file.path
        } else if let storage = browser.client as? S3Client, let folder = try? storage.resolve(browser.path ?? "/") {
            location = "s3://" + folder.bucket + "/" + folder.key
        } else {
            location = browser.path ?? "/"
        }
    }

    func prepare(in browser: FileBrowser) async {
        guard phase == .scanning else { return }
        do {
            guard revision == browser.sourceRevision, !browser.atBucketList,
                  let storage = browser.transferClient as? S3Client else { throw SFTPError.notReady }
            var entries = [S3Client.StoredObject]()
            for file in files {
                try Task.checkCancellation()
                if file.kind == .directory {
                    let folder = try storage.resolve(file.path)
                    let start = entries.count
                    let contents = try await storage.contents(of: folder) { amount in
                        await self.report(start + amount)
                    }
                    guard !contents.isEmpty else { throw SFTPError.failed("A folder disappeared. Refresh and retry.") }
                    entries.append(contentsOf: contents)
                } else {
                    guard file.kind == .file, let tag = file.eTag, !tag.isEmpty, tag != "*" else {
                        throw SFTPError.failed("Cannot verify the selection. Refresh and retry.")
                    }
                    entries.append(.init(target: try storage.object(file.path), tag: tag, size: file.size))
                }
            }
            try Task.checkCancellation()
            guard !entries.isEmpty, revision == browser.sourceRevision else { throw SFTPError.notReady }
            // Remove child objects before the folder marker. All entries come
            // from the same bucket and must be distinct even for Unicode keys.
            var seen = Set<Data>()
            guard entries.allSatisfy({ $0.target.bucket == entries[0].target.bucket &&
                seen.insert(Data($0.target.key.utf8)).inserted }) else {
                throw SFTPError.failed("Overlapping S3 selection. Refresh and retry.")
            }
            objects = entries
            count = objects.count
            markers = objects.lazy.filter(\.isFolderMarker).count
            phase = .review
        } catch {
            phase = .failed((error as? SFTPError)?.description ?? error.localizedDescription)
        }
    }

    private func report(_ value: Int) { count = value }

    func stop() { stopping = true }

    func confirm(in browser: FileBrowser) async {
        guard phase == .review, !stopping else { return }
        phase = .deleting
        do {
            for object in objects.reversed() {
                try Task.checkCancellation()
                guard !stopping, revision == browser.sourceRevision, !browser.stopped,
                      let storage = browser.transferClient as? S3Client else { throw CancellationError() }
                try await storage.removeUnchanged(object)
                removed += 1
            }
            phase = .finished
        } catch {
            let message = error is CancellationError ? "Deletion stopped." :
                (error as? SFTPError)?.description ?? error.localizedDescription
            phase = .failed("\(removed) of \(count) deletions confirmed. \(message)")
        }
        if revision == browser.sourceRevision, browser.path == directory, !browser.isLoading, !browser.stopped {
            browser.refresh()
        }
    }
}
