import Foundation
import Observation

@MainActor @Observable
final class PresignedLinks: Identifiable {
    let lifetime: FileBrowser.LinkLifetime
    let includesFolders: Bool
    private let change: Int
    private var files: [RemoteFile]
    private(set) var count = 0
    private(set) var completed = 0
    private(set) var reviewing = false
    var approved = false

    init(_ files: [RemoteFile], lifetime: FileBrowser.LinkLifetime, change: Int) {
        self.files = files
        self.lifetime = lifetime
        self.change = change
        includesFolders = files.contains { $0.kind == .directory }
    }

    func run(in browser: FileBrowser) async {
        guard browser.linkBatch === self else { return }
        guard let storage = browser.transferClient as? S3Client else {
            browser.linkBatch = nil
            return
        }
        do {
            if includesFolders && !approved {
                let expanded = try await Self.expand(files, using: storage) { self.count = $0 }
                guard !expanded.isEmpty else { throw SFTPError.failed("No objects found in the selected folders.") }
                files = expanded
                reviewing = true
                return
            }
            reviewing = false
            count = files.count
            let links = try await Self.sign(files, using: storage, seconds: lifetime.seconds) { self.completed = $0 }
            try Task.checkCancellation()
            guard browser.linkBatch === self else { return }
            guard browser.transferClient != nil else { throw SFTPError.notReady }
            guard browser.pasteboard.changeCount == change else {
                throw SFTPError.failed("Clipboard changed. Copy the links again.")
            }
            browser.publishLinks(links, count: count, lifetime: lifetime)
        } catch {
            guard !Task.isCancelled, browser.linkBatch === self else { return }
            let message = (error as? SFTPError)?.description ?? "Couldn’t prepare the download links."
            _ = browser.addActivity("Copy Presigned URLs", state: .failed(message))
        }
        if browser.linkBatch === self { browser.linkBatch = nil }
    }

    private nonisolated static func expand(_ files: [RemoteFile], using storage: S3Client,
                                            progress: @MainActor @Sendable (Int) -> Void) async throws -> [RemoteFile] {
        var pending = Array(files.reversed())
        var result: [RemoteFile] = []
        var visited = Set<Data>()
        while let file = pending.popLast() {
            try Task.checkCancellation()
            if file.kind == .directory {
                guard visited.insert(Data(file.path.utf8)).inserted else { continue }
                let children = try await storage.list(file.path).files
                pending.append(contentsOf: children.reversed())
            } else {
                result.append(file)
                if result.count.isMultiple(of: 100) { await progress(result.count) }
            }
        }
        await progress(result.count)
        return result
    }

    private nonisolated static func sign(_ files: [RemoteFile], using storage: S3Client, seconds: Int,
                                         progress: @MainActor @Sendable (Int) -> Void) async throws -> String {
        var result = ""
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let link = try storage.presignedDownloadURL(for: file, expiresIn: seconds)
            if index > 0 { result.append("\n") }
            result.append(link.absoluteString)
            if index.isMultiple(of: 50) { await progress(index + 1) }
        }
        return result
    }
}
