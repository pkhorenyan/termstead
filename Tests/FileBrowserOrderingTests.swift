import AppKit
import CryptoKit
import Testing
@testable import Termstead

/// Requests finish only when the test releases them. This reproduces network
/// reordering without depending on connection speed or a running server.
private actor ControlledFiles: FileSource {
    nonisolated var isLocal: Bool { false }
    typealias Listing = (path: String, files: [RemoteFile])
    private var listings: [String: CheckedContinuation<Listing, any Error>] = [:]
    private var homeRequest: CheckedContinuation<String, any Error>?
    private var waitsForHome = false
    private var saves: [Int: CheckedContinuation<Void, any Error>] = [:]
    private(set) var saveContents: [Data] = []
    private(set) var savedContents: Data?
    private(set) var activeSaves = 0
    private(set) var maximumActiveSaves = 0
    private var interruptedDownloads = 0
    private var folderCreation: CheckedContinuation<Void, any Error>?
    private var downloadDelay: Duration?
    private(set) var stagedDownload: URL?
    private var shellDirectory: String?
    private(set) var terminalDirectoryReads = 0

    func setShellDirectory(_ path: String) { shellDirectory = path }

    func failNextDownload() { interruptedDownloads += 1 }
    func holdNextDownload(for delay: Duration = .seconds(30)) { downloadDelay = delay }

    func holdHome() { waitsForHome = true }
    func hasHomeRequest() -> Bool { homeRequest != nil }
    func home() async throws -> String {
        if !waitsForHome { return "/" }
        return try await withCheckedThrowingContinuation { homeRequest = $0 }
    }
    func finishHome() { homeRequest?.resume(returning: "/"); homeRequest = nil }

    func list(_ path: String) async throws -> Listing {
        try await withCheckedThrowingContinuation { listings[path] = $0 }
    }
    func hasListing(_ path: String) -> Bool { listings[path] != nil }
    func finishListing(_ path: String, error: SFTPError? = nil, files: [RemoteFile] = []) {
        let reply = listings.removeValue(forKey: path)
        if let error { reply?.resume(throwing: error) } else { reply?.resume(returning: (path, files)) }
    }

    func replace(_ remote: String, with local: URL, matching expectedContents: SHA256Digest?) async throws {
        let data = try Data(contentsOf: local)
        let index = saveContents.count
        saveContents.append(data)
        activeSaves += 1
        maximumActiveSaves = max(maximumActiveSaves, activeSaves)
        defer { activeSaves -= 1 }
        try await withCheckedThrowingContinuation { saves[index] = $0 }
        savedContents = data
    }
    func finishSave(_ index: Int, error: SFTPError? = nil) {
        let reply = saves.removeValue(forKey: index)
        if let error { reply?.resume(throwing: error) } else { reply?.resume() }
    }

    func isDirectory(_ path: String) async -> Bool { false }
    func download(_ remote: String, recursive: Bool, to localDirectory: URL, as name: String) async throws {
        let target = localDirectory.appendingPathComponent(name)
        stagedDownload = target
        if let downloadDelay {
            self.downloadDelay = nil
            try Data("half".utf8).write(to: target)
            try await Task.sleep(for: downloadDelay)
        }
        if interruptedDownloads > 0 {
            interruptedDownloads -= 1
            try Data("half".utf8).write(to: target)
            throw SFTPError.failed("Connection lost")
        }
        try Data("complete".utf8).write(to: target)
    }
    func upload(_ local: URL, to remoteDirectory: String) async throws {}
    func makeDirectory(_ path: String) async throws {
        if path == "/original/new" {
            try await withCheckedThrowingContinuation { folderCreation = $0 }
        }
    }
    func isCreatingFolder() -> Bool { folderCreation != nil }
    func finishCreatingFolder(error: SFTPError?) {
        let request = folderCreation
        folderCreation = nil
        if let error { request?.resume(throwing: error) }
        else { request?.resume() }
    }
    func rename(_ path: String, to newPath: String) async throws {}
    func removeFile(_ path: String) async throws {}
    func removeDirectory(_ path: String) async throws {}
    func terminalDirectory() async -> String? {
        terminalDirectoryReads += 1
        return shellDirectory
    }
}

@MainActor
struct FileBrowserOrderingTests {
    @Test func remoteSearchFiltersTheCurrentListingAndClearsOnNavigation() async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        func entry(_ path: String, kind: RemoteFile.Kind = .file) -> RemoteFile {
            RemoteFile(name: RemotePath.name(of: path), path: path, kind: kind, size: 0,
                       modified: nil, permissions: "", owner: "", group: "")
        }
        let load = Task { await browser.load("/root") }
        try await wait { await client.hasListing("/root") }
        let folder = entry("/root/archive", kind: .directory)
        let report = entry("/root/report.log")
        let hidden = entry("/root/.report")
        await client.finishListing("/root", files: [report, hidden, folder])
        await load.value

        #expect(browser.visibleFiles == [folder, report])
        browser.select(folder)
        browser.select(report, modifiers: .command)
        browser.nameFilter = "  REPORT "
        #expect(browser.visibleFiles == [report])
        #expect(browser.selectedPaths == [report.path])
        #expect(browser.selectedFiles == [report])
        browser.showHidden = true
        #expect(Set(browser.visibleFiles) == [report, hidden])
        browser.nameFilter = "archive"
        #expect(browser.visibleFiles == [folder])
        #expect(browser.selectedFiles.isEmpty)
        browser.nameFilter = "report.txt"
        #expect(browser.visibleFiles.isEmpty)
        #expect(await !client.hasListing("/root"))
        #expect(await !client.hasListing("/root/archive"))

        let open = Task { await browser.load(folder.path) }
        try await wait { await client.hasListing("/root/archive") }
        let nested = entry("/root/archive/Report.txt")
        let other = entry("/root/archive/image.png")
        await client.finishListing(folder.path, files: [nested, other])
        await open.value
        #expect(browser.nameFilter.isEmpty)
        #expect(browser.visibleFiles == [other, nested])
    }

    @Test func remoteSearchWalksSubfoldersWithoutFollowingLinksOrHiddenFolders() async throws {
        let client = ControlledFiles()
        func entry(_ path: String, kind: RemoteFile.Kind = .file) -> RemoteFile {
            RemoteFile(name: RemotePath.name(of: path), path: path, kind: kind, size: 0,
                       modified: nil, permissions: "", owner: "", group: "")
        }
        var matches: [RemoteFile] = []
        let search = Task {
            try await RemoteFileSearch.run(query: "REPORT", from: "/root", using: client, showHidden: false) {
                matches.append(contentsOf: $0)
            }
        }
        defer { search.cancel() }
        try await wait { await client.hasListing("/root") }
        let first = entry("/root/report.log")
        let nested = entry("/root/archive/Report.txt")
        await client.finishListing("/root", files: [
            first, entry("/root/.hidden", kind: .directory), entry("/root/link", kind: .symlink),
            entry("/root/locked", kind: .directory), entry("/root/archive", kind: .directory)
        ])
        try await wait { await client.hasListing("/root/archive") }
        #expect(matches == [first])
        await client.finishListing("/root/archive", files: [nested])
        try await wait { await client.hasListing("/root/locked") }
        await client.finishListing("/root/locked", error: .failed("Permission denied"))
        let summary = try await search.value
        #expect(matches == [first, nested])
        #expect(summary.skippedFolders == 1)
        #expect(!summary.reachedLimit)
    }

    private func wait(_ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !(await condition()) {
            guard Date() < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func browser() -> (FileBrowser, ControlledFiles) {
        let client = ControlledFiles()
        let browser = FileBrowser(connection: nil)
        browser.clientOverride = client
        return (browser, client)
    }

    @Test func switchingTabsKeepsTheBrowsedFolderWithTerminalFollowingEnabled() async throws {
        let (browser, client) = browser()
        let previous = browser.followsTerminal
        defer { browser.followsTerminal = previous; browser.stop() }
        await client.setShellDirectory("/home")
        browser.followsTerminal = true
        // Let the explicit enabling of Follow Terminal finish first.
        try await wait { await client.hasListing("/home") }
        await client.finishListing("/home")
        try await wait { browser.path == "/home" && !browser.isLoading }
        let browse = Task { await browser.load("/var/log") }
        try await wait { await client.hasListing("/var/log") }
        await client.finishListing("/var/log")
        await browse.value
        let reads = await client.terminalDirectoryReads
        browser.isShown = false
        browser.isShown = true
        browser.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await client.terminalDirectoryReads == reads)
        #expect(browser.path == "/var/log")
        // A command in the hidden terminal should still be followed on return.
        browser.isShown = false
        await client.setShellDirectory("/tmp")
        browser.terminalMayHaveMoved()
        browser.isShown = true
        browser.start()
        try await wait { await client.hasListing("/tmp") }
        await client.finishListing("/tmp")
        try await wait { browser.path == "/tmp" && !browser.isLoading }
    }

    @Test(arguments: [true, false])
    func finishingFolderCreationDoesNotUndoNavigation(succeeds: Bool) async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        let original = Task { await browser.load("/original") }
        try await wait { await client.hasListing("/original") }
        await client.finishListing("/original")
        await original.value

        browser.makeDirectory(named: "new")
        try await wait { await client.isCreatingFolder() }
        let current = Task { await browser.load("/current") }
        try await wait { await client.hasListing("/current") }
        await client.finishListing("/current")
        await current.value

        let error = SFTPError.failed("Could not create folder.")
        await client.finishCreatingFolder(error: succeeds ? nil : error)
        try await wait { browser.activities.last?.state == (succeeds ? .done : .failed(error.description)) }
        #expect(browser.path == "/current")
        #expect(browser.selection == nil)
        #expect(!browser.isLoading)
    }

    @Test func changingSortReordersTheVisibleListAndKeepsSelectedPaths() async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        let older = Date(timeIntervalSince1970: 1)
        let newer = Date(timeIntervalSince1970: 2)
        func file(_ name: String, _ size: Int64, _ modified: Date?, kind: RemoteFile.Kind = .file) -> RemoteFile {
            RemoteFile(name: name, path: "/folder/\(name)", kind: kind, size: size,
                       modified: modified, permissions: "", owner: "", group: "")
        }
        let folder = file("z-folder", 4096, older, kind: .directory)
        let small = file("file2", 1, newer)
        let large = file("file10", 20, older)
        let undated = file("file20", 10, nil)
        let hidden = file(".hidden", 30, nil)
        let load = Task { await browser.load("/folder") }
        try await wait { await client.hasListing("/folder") }
        await client.finishListing("/folder", files: [large, hidden, folder, undated, small])
        await load.value
        #expect(browser.visibleFiles == [folder, small, large, undated])

        browser.select(small)
        browser.select(large, modifiers: .command)
        browser.sort(by: .size)
        #expect(browser.visibleFiles == [folder, small, undated, large])
        browser.sort(by: .size)
        #expect(browser.visibleFiles == [folder, large, undated, small])
        #expect(browser.selectedFiles == [large, small])

        browser.sort(by: .modified)
        #expect(browser.visibleFiles == [folder, small, large, undated])
        browser.sortAscending = true
        #expect(browser.visibleFiles == [folder, large, small, undated])
        browser.showHidden = true
        #expect(browser.visibleFiles == [folder, large, small, hidden, undated])
    }

    @Test func commandAndShiftClicksSelectSeveralFilesForOneCopy() async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        let names = ["alpha", "bravo", "charlie", "delta"]
        let files = names.map { name in
            RemoteFile(name: name, path: "/folder/\(name)", kind: .file, size: 1,
                       modified: nil, permissions: "-rw-r--r--", owner: "lab", group: "lab")
        }
        let load = Task { await browser.load("/folder") }
        try await wait { await client.hasListing("/folder") }
        await client.finishListing("/folder", files: files)
        await load.value
        browser.select(files[0])
        browser.select(files[2], modifiers: .command)
        #expect(Set(browser.selectedFiles.map(\.name)) == ["alpha", "charlie"])
        #expect(browser.filesForAction(on: files[1]).map(\.name) == ["bravo"])
        #expect(browser.filesForAction(on: files[2]).map(\.name) == ["alpha", "charlie"])
        browser.select(files[3], modifiers: .shift)
        #expect(Set(browser.selectedFiles.map(\.name)) == ["charlie", "delta"])
        browser.select(files[2], modifiers: .command)
        #expect(browser.selectedFiles.map(\.name) == ["delta"])
        browser.clearSelection()
        #expect(browser.selectedFile == nil)
        #expect(browser.selectedFiles.isEmpty)
        browser.select(files[0], modifiers: .shift)
        #expect(browser.selectedFiles.map(\.name) == ["alpha"])
    }

    @Test func localMetadataAloneLooksEmptyButHiddenUserFilesCanBeRevealed() async throws {
        let directory = try localFile().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.removeItem(at: directory.appendingPathComponent("config"))
        try Data().write(to: directory.appendingPathComponent(".DS_Store"))
        let browser = FileBrowser(localFiles: LocalFiles())
        await browser.load(directory.path)
        #expect(browser.visibleFiles.isEmpty)
        #expect(!browser.hasHiddenContents)
        try Data().write(to: directory.appendingPathComponent(".env"))
        await browser.load(directory.path)
        #expect(browser.hasHiddenContents)
        browser.showHidden = true
        #expect(browser.visibleFiles.contains { $0.name == ".env" })
    }

    @Test func transferConflictIsVisibleOnItsBackgroundConnection() async throws {
        let source = try localFile()
        let root = source.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data("existing".utf8).write(to: destination.appendingPathComponent(source.lastPathComponent))
        let connection = Connection(sessionID: nil, title: "Test", address: "", keyDescription: "", isLocalShell: true)
        let tabs = ConnectionStore()
        tabs.add(connection)
        defer { tabs.closeAll() }
        let browser = connection.fileBrowser
        browser.clientOverride = LocalFiles()
        let appearance = ConnectionStore.WorkspaceLayout(sidebarWidth: 300, sidebarHidden: false,
            sidebarSide: "left", sidebarTab: "files", columns: 0.5, rows: 0.5)
        tabs.saveWorkspace(name: "Files", appearance: appearance)
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        _ = tabs.switchWorkspace(nil, appearance: appearance, sessions: sessions)
        browser.upload([source], into: destination.path)
        try await wait { browser.transfers.conflict != nil }
        #expect(tabs.fileConflictTabs.map(\.id) == [connection.id])
        let conflict = try #require(browser.transfers.conflict)
        browser.transfers.resolve(conflict.id, with: .skip, forBatch: false)
        try await wait { browser.activities.last?.state == .skipped }
        #expect(tabs.fileConflictTabs.isEmpty)
    }

    @Test func workspaceDownloadWaitsForItsOwnDirectoryEvenAfterFailure() async throws {
        let source = try localFile()
        let root = source.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let previous = root.appendingPathComponent("previous")
        let missing = root.appendingPathComponent("missing")
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: false)
        let local = FileBrowser(localFiles: LocalFiles())
        let remote = FileBrowser(localFiles: LocalFiles())
        defer { local.stop(); remote.stop() }
        await remote.load(root.path)
        let file = try #require(remote.files.first { $0.name == "config" })
        await local.load(previous.path)
        try #require(local.downloadDestination != nil)
        local.restoreLocalDirectory(missing.path)
        #expect(local.downloadDestination == nil)
        #expect(local.path == nil)
        remote.download([file], into: local)
        try await wait { !local.isLoading }
        #expect(local.problem != nil)
        #expect(local.displayedPath == missing.path)
        remote.download([file], into: local)
        #expect(remote.activities.isEmpty)
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: false)
        local.refresh()
        try await wait { local.downloadDestination != nil }
        remote.download([file], into: local)
        try await wait { remote.activities.last?.state == .done }
        #expect(FileManager.default.fileExists(atPath: missing.appendingPathComponent("config").path))
        #expect(!FileManager.default.fileExists(atPath: previous.appendingPathComponent("config").path))
    }

    @Test func rapidWorkspaceSwitchInvalidatesPreviousLocalNavigation() async throws {
        let root = try localFile().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = FileBrowser(localFiles: LocalFiles())
        defer { local.stop() }
        local.restoreLocalDirectory(root.path)
        local.restoreLocalDirectory(nil)
        await Task.yield()
        #expect(local.displayedPath == nil)
        #expect(local.downloadDestination == nil)
        #expect(!local.isLoading)
    }

    @Test func anOldListingCannotReplaceTheNewDirectory() async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        let old = Task { await browser.load("/old") }
        try await wait { await client.hasListing("/old") }
        let new = Task { await browser.load("/new") }
        try await wait { await client.hasListing("/new") }
        await client.finishListing("/new")
        await new.value
        #expect(browser.path == "/new" && !browser.isLoading)
        await client.finishListing("/old")
        await old.value
        #expect(browser.path == "/new" && browser.problem == nil)
    }

    @Test func anOldErrorCannotClearTheNewLoadingStateOrBecomeItsProblem() async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        let old = Task { await browser.load("/old") }
        try await wait { await client.hasListing("/old") }
        let new = Task { await browser.load("/new") }
        try await wait { await client.hasListing("/new") }
        await client.finishListing("/old", error: .failed("old failure"))
        await old.value
        #expect(browser.isLoading && browser.problem == nil)
        await client.finishListing("/new")
        await new.value
        #expect(browser.path == "/new" && !browser.isLoading)
    }

    @Test func aSlowHomeRequestCannotStartAnObsoleteListing() async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        await client.holdHome()
        let old = Task { await browser.load(nil) }
        try await wait { await client.hasHomeRequest() }
        let new = Task { await browser.load("/new") }
        try await wait { await client.hasListing("/new") }
        await client.finishListing("/new")
        await new.value
        await client.finishHome()
        await old.value
        #expect(browser.path == "/new")
        #expect(await !client.hasListing("/"))
    }

    @Test func aClosedBrowserIgnoresAListingStillInFlight() async throws {
        let (browser, client) = browser()
        let load = Task { await browser.load("/old") }
        try await wait { await client.hasListing("/old") }
        browser.stop()
        await client.finishListing("/old")
        await load.value
        #expect(browser.path == nil && browser.files.isEmpty && !browser.isLoading)
    }

    @Test func aWaitingConnectionCanRetryWithoutCancellingItsOwnRequest() async throws {
        let (browser, client) = browser()
        defer { browser.stop() }
        browser.isShown = true
        let first = Task { await browser.load("/ready") }
        try await wait { await client.hasListing("/ready") }
        await client.finishListing("/ready", error: .notReady)
        await first.value
        try await wait { await client.hasListing("/ready") }
        await client.finishListing("/ready")
        try await wait { browser.path == "/ready" && !browser.isLoading }
        #expect(browser.problem == nil)
    }

    private func localFile() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sb-edit-order-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("config")
        try Data("first".utf8).write(to: file)
        return file
    }

    @Test func downloadsTheSelectionAndReportsSpeedWhileAFileIsGrowing() async throws {
        let (browser, client) = browser()
        let folder = try localFile().deletingLastPathComponent()
        defer { browser.stop(); try? FileManager.default.removeItem(at: folder) }
        browser.downloadsDirectory = folder
        let files = ["one", "two"].map {
            RemoteFile(name: $0, path: "/remote/" + $0, kind: .file, size: 8,
                       modified: nil, permissions: "rw-r--r--", owner: "lab", group: "lab")
        }
        await client.holdNextDownload(for: .seconds(2))
        browser.downloadToDownloads(files)
        try await wait {
            browser.activities.contains { ($0.transferRate ?? 0) > 0 && ($0.transferETA ?? 0) > 0 }
        }
        // The atomic rename precedes stage cleanup and the queue's completion notification.
        try await wait { browser.activities.count(where: { $0.state == .done }) == 2 }
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) })
    }

    @Test func copyToDownloadsRejectsItselfAndAncestorsButContinuesTheBatch() async throws {
        let file = try localFile()
        let root = file.deletingLastPathComponent()
        let downloads = root.appendingPathComponent("Downloads")
        let alias = root.appendingPathComponent("alias")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: downloads, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: alias, withDestinationURL: downloads)
        let browser = FileBrowser(localFiles: LocalFiles())
        defer { browser.stop() }
        browser.downloadsDirectory = alias
        await browser.load(root.path)
        let folder = try #require(browser.files.first { $0.name == "Downloads" })
        let document = try #require(browser.files.first { $0.name == "config" })
        let parent = RemoteFile(name: root.lastPathComponent, path: root.path, kind: .directory,
                                size: 0, modified: nil, permissions: "", owner: "", group: "")
        browser.downloadToDownloads([folder, parent, document])
        try await wait { browser.activities.last?.state == .done }
        let rejected = FileBrowser.Activity.State.failed("A folder cannot be copied into itself.")
        #expect(browser.activities.map(\.state) == [rejected, rejected, .done])
        #expect(try manager.contentsOfDirectory(atPath: downloads.path) == ["config"])
        #expect(try Data(contentsOf: downloads.appendingPathComponent("config")) == Data("first".utf8))
    }

    @Test func allPermissionBitsRoundTripThroughProperties() {
        var file = RemoteFile(name: "entry", path: "/entry", kind: .file, size: 0,
                              modified: nil, permissions: "", owner: "", group: "")
        #expect(file.permissionMode == nil)
        #expect(LocalFiles.permissions(0o1777) == "rwxrwxrwt")
        #expect(LocalFiles.permissions(0o7644) == "rwSr-Sr-T")
        for mode: UInt16 in 0...0o7777 {
            file.permissions = LocalFiles.permissions(mode)
            #expect(file.permissionMode == mode)
        }
    }

    @Test func localDirectoryPropertiesKeepTheStickyBit() async throws {
        let root = try localFile().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try #require(chmod(folder.path, 0o1777) == 0)
        let browser = FileBrowser(localFiles: LocalFiles())
        defer { browser.stop() }
        await browser.load(root.path)
        let entry = try #require(browser.files.first { $0.name == "shared" })
        #expect(entry.permissionMode == 0o1777)
        browser.changePermissions(of: entry, to: 0o1775)
        try await wait { browser.files.contains { $0.name == "shared" && $0.permissionMode == 0o1775 } }
    }

    @Test func filePropertiesApplyLocalPermissions() async throws {
        let url = try localFile()
        let folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let browser = FileBrowser(localFiles: LocalFiles())
        defer { browser.stop() }
        await browser.load(folder.path)
        let file = try #require(browser.files.first { $0.name == url.lastPathComponent })
        browser.changePermissions(of: file, to: 0o640)
        try await wait { browser.activities.contains { $0.state == .done } }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
    }

    @Test func interruptedAndCancelledDownloadsNeverPublishPartialFiles() async throws {
        let (browser, client) = browser()
        let folder = try localFile().deletingLastPathComponent()
        defer { browser.stop(); try? FileManager.default.removeItem(at: folder) }
        browser.downloadsDirectory = folder
        let file = RemoteFile(name: "report", path: "/remote/report", kind: .file, size: 8,
                              modified: nil, permissions: "rw-r--r--", owner: "lab", group: "lab")
        await client.failNextDownload()
        browser.download(file)
        try await wait { browser.activities.first?.state == .failed("Connection lost") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["config"])
        let failed = try #require(browser.activities.first)
        browser.transfers.retry([failed.id])
        try await wait { browser.activities.first?.state == .done }
        let result = folder.appendingPathComponent(file.name)
        #expect(try String(contentsOf: result, encoding: .utf8) == "complete")

        let another = RemoteFile(name: "cancelled", path: "/remote/cancelled", kind: .file, size: 8,
                                 modified: nil, permissions: "rw-r--r--", owner: "lab", group: "lab")
        await client.holdNextDownload()
        browser.download(another)
        try await wait { await client.stagedDownload?.lastPathComponent == another.name }
        let pending = try #require(browser.activities.last)
        #expect(pending.state != .done)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(another.name).path))
        browser.transfers.cancel(pending.id)
        try await wait { browser.activities.last?.state == .cancelled }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["config", "report"])
    }

    @Test func savesOfOneFileAreSerializedAndUseImmutableCopies() async throws {
        let (browser, client) = browser()
        let local = try localFile()
        defer { browser.stop(); try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        browser.saveBack("config", local: local, remote: "/config")
        try await wait { await client.saveContents.count == 1 }
        try Data("second".utf8).write(to: local, options: .atomic)
        browser.saveBack("config", local: local, remote: "/config")
        try await Task.sleep(for: .milliseconds(30))
        #expect(await client.saveContents.count == 1)
        await client.finishSave(0)
        try await wait { await client.saveContents.count == 2 }
        #expect(await client.saveContents == [Data("first".utf8), Data("second".utf8)])
        #expect(await client.maximumActiveSaves == 1)
        await client.finishSave(1)
        try await wait { await client.activeSaves == 0 }
        #expect(await client.savedContents == Data("second".utf8))
        try await wait { browser.activities.allSatisfy { $0.state == .done } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: local.deletingLastPathComponent().path) == ["config"])
    }

    @Test func aChangedDestinationNeedsAnotherChoiceEvenWithBatchReplace() async throws {
        let (browser, client) = browser()
        let destination = try localFile()
        defer { browser.stop(); try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }
        browser.downloadsDirectory = destination.deletingLastPathComponent()
        let file = RemoteFile(name: "config", path: "/remote/config", kind: .file, size: 8,
                              modified: nil, permissions: "rw-r--r--", owner: "lab", group: "lab")
        await client.holdNextDownload(for: .milliseconds(500))
        browser.download(file)
        try await wait { browser.transfers.conflict != nil }
        let firstConflict = try #require(browser.transfers.conflict)
        browser.transfers.resolve(firstConflict.id, with: .replace, forBatch: true)
        try await wait { await client.stagedDownload != nil }
        let external = Data("changed elsewhere".utf8)
        try external.write(to: destination, options: .atomic)
        try await wait { browser.activities.first.map(browser.transfers.canRetry) == true }
        browser.transfers.retry([firstConflict.id])
        try await wait { browser.transfers.conflict != nil }
        #expect(browser.transfers.conflict?.id == firstConflict.id)
        #expect(try Data(contentsOf: destination) == external)
        browser.transfers.resolve(firstConflict.id, with: .skip, forBatch: false)
        try await wait { browser.activities.first?.state == .skipped }
    }

    @Test func changingHostsDropsPendingEditorSaves() async throws {
        let (browser, previous) = browser()
        let replacement = ControlledFiles()
        let local = try localFile()
        defer { browser.stop(); try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        browser.saveBack("config", local: local, remote: "/config")
        try await wait { await previous.saveContents.count == 1 }
        browser.saveBack("config", local: local, remote: "/config")
        browser.sourceChanged()
        browser.clientOverride = replacement
        await previous.finishSave(0)
        try await wait { await previous.activeSaves == 0 }
        browser.saveBack("config", local: local, remote: "/config")
        try await wait { await replacement.saveContents.count == 1 }
        #expect(await previous.saveContents.count == 1)
        await replacement.finishSave(0)
        try await wait { await replacement.activeSaves == 0 }
    }

    @Test func aFailedSaveDoesNotPreventTheNextVersionFromBeingUploaded() async throws {
        let (browser, client) = browser()
        let local = try localFile()
        defer { browser.stop(); try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        browser.saveBack("config", local: local, remote: "/config")
        try await wait { await client.saveContents.count == 1 }
        try Data("second".utf8).write(to: local)
        browser.saveBack("config", local: local, remote: "/config")
        await client.finishSave(0, error: .failed("upload failed"))
        try await wait { await client.saveContents.count == 2 }
        await client.finishSave(1)
        try await wait { await client.activeSaves == 0 }
        #expect(await client.savedContents == Data("second".utf8))
        #expect(browser.activities.contains { $0.state == .failed("upload failed") })
    }

    @Test func quittingCleansOnlyUnchangedEditsAcrossTabs() async throws {
        let tabs = ConnectionStore()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { tabs.closeAll(); try? FileManager.default.removeItem(at: folder) }
        var copies: [URL] = []
        for kind in [SessionKind.ssh, .sftp, .sftp] {
            let tab = Connection(sessionID: nil, title: "Test", address: "", keyDescription: "", kind: kind)
            tabs.add(tab)
            let browser = tab.fileBrowser
            browser.editDirectory = folder
            browser.clientOverride = ControlledFiles()
            let count = copies.count
            browser.openDocument = { copies.append($0) }
            browser.open(RemoteFile(name: "config", path: "/config", kind: .file, size: 8,
                                    modified: nil, permissions: "", owner: "", group: ""))
            try await wait { copies.count > count }
        }
        // One known offline save and one write still inside the watcher debounce.
        let changed = Data("pending".utf8)
        try changed.write(to: copies[1], options: .atomic)
        try await wait { tabs.connections[1].fileBrowser.activities.contains { $0.localURL == copies[1] } }
        try changed.write(to: copies[2], options: .atomic)
        let delegate = AppDelegate()
        delegate.connectionStore = tabs
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(!FileManager.default.fileExists(atPath: copies[0].path))
        #expect(try Data(contentsOf: copies[1]) == changed)
        #expect(try Data(contentsOf: copies[2]) == changed)
        #expect(tabs.connections.count == 3)
    }

    @Test(arguments: [false, true])
    func closingBeforeUploadKeepsTheLatestEdit(waitForWatcher: Bool) async throws {
        let (browser, client) = browser()
        browser.editDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: browser.editDirectory) }
        var opened: URL?
        browser.openDocument = { opened = $0 }
        browser.open(RemoteFile(name: "config", path: "/config", kind: .file, size: 8,
                                modified: nil, permissions: "", owner: "", group: ""))
        try await wait { opened != nil }
        let local = try #require(opened)
        browser.clientOverride = nil
        let attributes = try FileManager.default.attributesOfItem(atPath: local.path)
        let originalDate = try #require(attributes[.modificationDate] as? Date)
        let handle = try FileHandle(forWritingTo: local)
        try handle.write(contentsOf: Data("modified".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: local.path)
        if waitForWatcher {
            try await wait { browser.activities.contains { $0.localURL == local } }
            browser.sourceChanged()
            browser.clientOverride = client
            browser.sourceReady()
        }
        browser.stop()
        #expect(try Data(contentsOf: local) == Data("modified".utf8))
        #expect(await client.saveContents.isEmpty)
    }

    @Test func closingTheTabCancelsQueuedSaves() async throws {
        let (browser, client) = browser()
        let local = try localFile()
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        browser.saveBack("config", local: local, remote: "/config")
        try await wait { await client.saveContents.count == 1 }
        browser.saveBack("config", local: local, remote: "/config")
        browser.stop()
        await client.finishSave(0)
        try await wait { await client.activeSaves == 0 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await client.saveContents.count == 1)
    }
}
