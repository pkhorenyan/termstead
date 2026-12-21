import AppKit
import SwiftUI
import Testing
@testable import Termstead

@MainActor
struct RemoteClipboardTests {
    private func storage() throws -> S3Client {
        S3Client(signer: try S3Signer(endpoint: "http://127.0.0.1:19091", options: S3Options(bucket: "termstead-lab"),
                                      accessKey: "example", secret: "example-secret"))
    }

    private func board() -> NSPasteboard { NSPasteboard(name: .init("remote-copy-\(UUID())")) }

    private func wait(_ browser: FileBrowser, until condition: () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            if case .failed(let reason) = browser.activities.last?.state {
                throw SFTPError.failed(reason)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw SFTPError.failed("Timed out waiting for the transfer.")
    }

    @Test func deleteShortcutsOnlyUseDeleteKeys() {
        #expect(FileBrowserView.isDeleteShortcut(.delete, modifiers: .command))
        #expect(FileBrowserView.isDeleteShortcut(.delete, modifiers: []))
        #expect(FileBrowserView.isDeleteShortcut(.deleteForward, modifiers: []))
        #expect(!FileBrowserView.isDeleteShortcut(.delete, modifiers: [.command, .option]))
        #expect(!FileBrowserView.isDeleteShortcut("x", modifiers: .command))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func cutWaitsForPasteAndStaysInItsOriginalConnection() async throws {
        let storage = try storage()
        let source = FileBrowser(connection: nil)
        let other = FileBrowser(connection: nil)
        let board = board()
        defer { source.stop(); other.stop(); board.releaseGlobally() }
        for browser in [source, other] {
            browser.clientOverride = storage
            browser.pasteboard = board
        }
        let root = "/cut-\(UUID())"
        let destination = root + "/to"
        try await storage.makeDirectory(destination)
        for name in ["a", "b"] {
            try await storage.send("PUT", storage.object(root + "/" + name), body: Data(name.utf8))
        }
        await source.load(root)
        await other.load(destination)
        let files = source.files.filter { $0.kind == .file }
        for file in files { source.select(file, modifiers: .command) }
        source.cutSelected()
        #expect(source.activities.isEmpty)
        #expect(RemoteSelection.read(board)?.isCut == true)
        #expect(source.cancelCut())
        #expect(RemoteSelection.read(board) == nil)
        source.cutSelected()
        board.clearContents()
        board.setString("later", forType: .string)
        #expect(!source.cancelCut())
        #expect(board.string(forType: .string) == "later")
        source.cutSelected()
        other.paste()
        #expect(other.pendingRelay == nil)
        #expect(RemoteSelection.read(board)?.isCut == true)
        let before = try await storage.list(root)
        #expect(before.files.filter { $0.kind == .file }.count == 2)
        source.paste(into: destination)
        #expect(RemoteSelection.read(board) == nil)
        try await wait(source) { source.files.allSatisfy { $0.kind == .directory } && !source.isLoading }
        let moved = try await storage.list(destination)
        #expect(Set(moved.files.map(\.name)) == ["a", "b"])
        for file in moved.files { try await storage.removeFile(file.path) }
        try await storage.removeDirectory(destination)
    }

    @Test func multipleLinksAndClipboardChange() async throws {
        let browser = FileBrowser(connection: nil)
        let board = board()
        defer { browser.stop(); board.releaseGlobally() }
        browser.clientOverride = try storage()
        browser.pasteboard = board
        let files = ["a +", "б"].map {
            RemoteFile(name: $0, path: "/" + $0, kind: .file, size: 12, modified: nil,
                       permissions: "", owner: "", group: "")
        }
        browser.copyPresignedURLs(for: files, lifetime: .hour)
        let task = try #require(browser.linkBatch)
        await task.run(in: browser)
        let links = try #require(board.string(forType: .string)).split(separator: "\n")
        #expect(links.count == 2)
        #expect(links.allSatisfy { $0.contains("X-Amz-Expires=3600") })
        #expect(links.first?.contains("a%20%2B") == true)
        #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        browser.copyPresignedURLs(for: files, lifetime: .week)
        board.clearContents()
        board.setString("later", forType: .string)
        await browser.linkBatch?.run(in: browser)
        #expect(board.string(forType: .string) == "later")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func changedSourceAndCancelledPastePreserveOriginals() async throws {
        let storage = try storage()
        let browser = FileBrowser(connection: nil)
        let board = board()
        defer { browser.stop(); board.releaseGlobally() }
        browser.pasteboard = board
        browser.clientOverride = storage
        let folder = "/guard-\(UUID())"
        let path = folder + "/item"
        let destination = folder + "/other"
        let target = try storage.object(path)
        try await storage.makeDirectory(destination)
        try await storage.send("PUT", target, body: Data("old".utf8))
        await browser.load(folder)
        browser.select(try #require(browser.files.first { $0.name == "item" }))
        browser.copySelected()
        browser.paste(into: destination, move: true)
        let id = try #require(browser.activities.last?.id)
        browser.transfers.cancel(id)
        try await wait(browser) { browser.activities.last?.state == .cancelled }
        try await storage.send("PUT", target, body: Data("new".utf8))
        browser.paste(into: destination, move: true)
        try await wait(browser) {
            if case .failed = browser.activities.last?.state { return true }
            return false
        }
        let (bytes, _) = try await storage.send("GET", target)
        #expect(bytes == Data("new".utf8))
        let listing = try await storage.list(destination)
        #expect(listing.files.isEmpty)
        try await storage.removeFile(path)
        try await storage.removeDirectory(destination)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func deferredPasteAndRecursiveLinks() async throws {
        let storage = try storage()
        let browser = FileBrowser(connection: nil)
        let board = board()
        defer { browser.stop(); board.releaseGlobally() }
        browser.pasteboard = board
        browser.clientOverride = storage
        let folder = "/clipboard-\(UUID())"
        try await storage.makeDirectory(folder + "/original/sub")
        try await storage.makeDirectory(folder + "/other")
        for suffix in ["/original/sub/one", "/original/.hidden"] {
            try await storage.send("PUT", storage.object(folder + suffix), body: Data("sample".utf8))
        }
        await browser.load(folder)
        let original = try #require(browser.files.first { $0.name == "original" })
        browser.select(original)
        browser.copySelected()
        #expect(browser.activities.isEmpty)
        #expect(board.string(forType: .fileURL) == nil)
        #expect(board.string(forType: .string) == nil)
        #expect(RemoteSelection.read(board)?.files == [original])
        browser.paste(into: folder + "/other")
        try await wait(browser) { browser.activities.last?.state == .done }
        browser.paste(into: folder + "/other")
        try await wait(browser) { browser.transfers.conflict != nil }
        let conflict = try #require(browser.transfers.conflict)
        #expect(!conflict.canReplace)
        browser.transfers.resolve(conflict.id, with: .skip, forBatch: false)
        browser.copyPresignedURLs(for: [original], lifetime: .day)
        let batch = try #require(browser.linkBatch)
        await batch.run(in: browser)
        #expect(batch.reviewing && batch.count == 2)
        #expect(RemoteSelection.read(board)?.files == [original])
        batch.approved = true
        await batch.run(in: browser)
        let links = try #require(board.string(forType: .string))
        #expect(links.contains("original/.hidden?") && links.contains("original/sub/one?"))
        #expect(links.split(separator: "\n").count == 2)
        await browser.load(folder + "/original/sub")
        let one = try #require(browser.files.first)
        browser.select(one)
        browser.copySelected()
        browser.paste(into: folder, move: true)
        try await wait(browser) { browser.activities.last?.state == .done }
        let moved = try await storage.list(folder)
        #expect(moved.files.contains { $0.name == "one" })
        let old = try await storage.list(folder + "/original/sub")
        #expect(old.files.isEmpty)
        browser.sourceChanged()
        #expect(RemoteSelection.read(board)?.client == nil)
        for suffix in ["/one", "/other/original/sub/one", "/other/original/.hidden", "/original/.hidden"] {
            try await storage.removeFile(folder + suffix)
        }
        for suffix in ["/original/sub", "/other/original/sub", "/other"] {
            try await storage.removeDirectory(folder + suffix)
        }
    }

    /// Set TERMSTEAD_SFTP_FIXTURE to a private directory with sshconfig and
    /// an active ssh.sock for the disposable TestLab "lab" alias.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_SFTP_FIXTURE"] != nil &&
                        ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func directAndRelayedTransfers() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["TERMSTEAD_SFTP_FIXTURE"])
        let sftp = SFTPClient(configPath: dir + "/sshconfig", controlPath: dir + "/ssh.sock", alias: "lab", usesOnlySFTP: true)
        let storage = try storage()
        let remote = FileBrowser(connection: nil)
        let s3 = FileBrowser(connection: nil)
        let board = board()
        defer { remote.stop(); s3.stop(); board.releaseGlobally() }
        remote.pasteboard = board
        s3.pasteboard = board
        remote.clientOverride = sftp
        s3.clientOverride = storage
        let name = "clipboard-\(UUID())"
        let bucket = "/" + name
        let root = RemotePath.join(try await sftp.home(), name)
        try await sftp.makeDirectory(root)
        do {
            try await exercise(sftp: sftp, storage: storage, root: root, bucket: bucket, remote: remote, s3: s3)
        } catch {
            try? await sftp.removeDirectory(root)
            try? await clean(storage, bucket)
            throw error
        }
        try await sftp.removeDirectory(root)
        try await clean(storage, bucket)
    }

    private func clean(_ storage: S3Client, _ bucket: String) async throws {
        for suffix in ["/in", "/out"] {
            let path = bucket + suffix
            for file in try await storage.list(path).files { try await storage.removeFile(file.path) }
            try await storage.removeDirectory(path)
        }
    }

    private func exercise(sftp: SFTPClient, storage: S3Client, root: String, bucket: String,
                          remote: FileBrowser, s3: FileBrowser) async throws {
        let name = "данные + 1.bin"
        var data = Data(repeating: 0x55, count: 16 * 1024 * 1024 + 873)
        for i in stride(from: 0, to: data.count, by: 4093) { data[i] = UInt8(truncatingIfNeeded: i) }
        try await storage.makeDirectory(bucket + "/in")
        try await storage.makeDirectory(bucket + "/out")
        try await storage.send("PUT", storage.object(bucket + "/in/" + name), body: data)
        await s3.load(bucket + "/in")
        let original = try #require(s3.files.first)
        s3.select(original)
        s3.copySelected()
        await remote.load(root)
        remote.paste()
        let first = try #require(remote.pendingRelay)
        #expect(remote.activities.isEmpty)
        remote.pendingRelay = nil
        remote.transfers.paste(first, relay: true)
        try await wait(remote) { remote.files.contains { $0.name == name } }
        let file = try #require(remote.files.first { $0.name == name })
        try await sftp.makeDirectory(root + "/direct")
        remote.select(file)
        remote.copySelected()
        let last = remote.activities.last?.id
        remote.paste(into: root + "/direct")
        try await wait(remote) { (remote.activities.last?.id != last && remote.activities.last?.state == .done) || remote.pendingRelay != nil }
        #expect(remote.pendingRelay == nil)
        await remote.load(root + "/direct")
        let copy = try #require(remote.files.first)
        #expect(copy.size == data.count)
        remote.select(copy)
        remote.copySelected()
        await s3.load(bucket + "/out")
        s3.paste(move: true)
        #expect(s3.pendingRelay == nil)
        if let id = s3.activities.last?.id { s3.dismiss(id) }
        s3.paste()
        let second = try #require(s3.pendingRelay)
        s3.pendingRelay = nil
        s3.transfers.paste(second, relay: true)
        try await wait(s3) { s3.files.contains { $0.name == name } }
        let (received, _) = try await storage.send("GET", storage.object(bucket + "/out/" + name))
        #expect(received == data)
        let listing = try await sftp.list(root)
        #expect(listing.files.contains { $0.name == name })
        #expect(!listing.files.contains { $0.name.hasPrefix(SFTPStageJournal.prefix) })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_SFTP_LEGACY"] != nil))
    func noCopyExtensionRequiresConfirmation() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["TERMSTEAD_SFTP_LEGACY"])
        let sftp = SFTPClient(configPath: dir + "/legacyconfig", controlPath: dir + "/legacy.sock",
                              alias: "lab", usesOnlySFTP: true)
        let browser = FileBrowser(connection: nil)
        let board = board()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { browser.stop(); board.releaseGlobally(); try? FileManager.default.removeItem(at: temp) }
        browser.clientOverride = sftp
        browser.pasteboard = board
        let root = RemotePath.join(try await sftp.home(), "relay-\(UUID())")
        let data = Data("through memory".utf8)
        let local = temp.appendingPathComponent("file")
        try data.write(to: local)
        try await sftp.makeDirectory(root)
        do {
            try await sftp.makeDirectory(root + "/folder")
            try await sftp.makeDirectory(root + "/other")
            try await sftp.upload(local, to: root + "/folder")
            await browser.load(root)
            let folder = try #require(browser.files.first { $0.name == "folder" })
            browser.select(folder)
            browser.copySelected()
            browser.paste(into: root + "/other")
            try await wait(browser) { browser.pendingRelay != nil }
            let request = try #require(browser.pendingRelay)
            #expect(browser.activities.isEmpty)
            let initial = try await sftp.list(root + "/other")
            #expect(initial.files.isEmpty)
            browser.pendingRelay = nil
            browser.transfers.paste(request, relay: true)
            try await wait(browser) { browser.activities.last?.state == .done }
            try await sftp.download(root + "/other/folder/file", recursive: false, to: temp, as: "check")
            let received = try Data(contentsOf: temp.appendingPathComponent("check"))
            #expect(received == data)
            await browser.load(root + "/folder")
            let original = try #require(browser.files.first)
            browser.select(original)
            browser.cutSelected()
            #expect(RemoteSelection.read(board)?.isCut == true)
            browser.paste(into: root)
            #expect(RemoteSelection.read(board) == nil)
            try await wait(browser) { browser.files.isEmpty && !browser.isLoading }
            let moved = try await sftp.list(root)
            #expect(moved.files.contains { $0.name == "file" })
        } catch {
            try? await sftp.removeDirectory(root)
            throw error
        }
        try await sftp.removeDirectory(root)
    }
}

extension RemoteClipboardTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_FAULTS"] == "1"),
          arguments: [false, true])
    func serverCopyBetweenScopedAndUnscopedTabs(refused: Bool) async throws {
        func routed(_ bucket: String) throws -> S3Client {
            S3Client(signer: try S3Signer(endpoint: "http://127.0.0.1:19093",
                options: S3Options(bucket: bucket), accessKey: "example", secret: "example-secret"))
        }
        let source = FileBrowser(connection: nil)
        let target = FileBrowser(connection: nil)
        let pasteboard = board()
        defer { source.stop(); target.stop(); pasteboard.releaseGlobally() }
        let reader = try routed("termstead-lab")
        let writer = try routed("")
        source.clientOverride = reader
        target.clientOverride = writer
        source.pasteboard = pasteboard
        target.pasteboard = pasteboard
        let root = (refused ? "/reject-copy-" : "/direct-only-") + UUID().uuidString
        let destination = "/termstead-lab" + root + "/to"
        let data = Data("a test".utf8)
        try await reader.send("PUT", reader.object(root + "/from/a b.txt"), body: data)
        try await writer.makeDirectory(destination)
        await source.load(root + "/from")
        await target.load(destination)
        source.select(try #require(source.files.first))
        source.copySelected()
        target.paste()
        #expect(target.pendingRelay == nil)
        if refused {
            try await wait(target) { target.transfers.conflict != nil }
            let conflict = try #require(target.transfers.conflict)
            #expect(conflict.offerRelay)
            #expect(try await writer.list(destination).files.isEmpty)
            target.transfers.acceptRelay(conflict.id)
        }
        try await wait(target) { target.activities.last?.state == .done }
        let direct = try storage()
        let (bytes, _) = try await direct.send("GET", direct.object(root + "/to/a b.txt"))
        #expect(bytes == data)
        for folder in ["from", "to"] { try await direct.removeFile(root + "/" + folder + "/a b.txt") }
        try await direct.removeDirectory(root + "/to")
    }
}
