import AppKit
import CryptoKit
import Observation

/// The Files panel's state for one tab: where it is, what is there, and what
/// is being transferred. Lives as long as its `Connection`, so switching tabs
/// and back keeps the folder you were in.
@MainActor
@Observable
final class FileBrowser {
    enum SortField: String, CaseIterable, Identifiable {
        case name = "Name"
        case size = "Size"
        case modified = "Date Modified"
        case permissions = "Permissions"
        case owner = "Owner"
        case group = "Group"

        var id: Self { self }
        static let metadata: [Self] = [.permissions, .owner, .group]

        func metadataValue(for file: RemoteFile) -> String {
            switch self {
            case .permissions: file.permissions
            case .owner: file.owner
            case .group: file.group
            default: ""
            }
        }
    }

    enum ListStyle: String, CaseIterable, Identifiable {
        case compact = "Compact List"
        case detailed = "Detailed List"

        var id: Self { self }
    }

    /// One line in the panel's activity strip.
    struct Activity: Identifiable, Equatable {
        enum State: Equatable {
            case queued
            case waitingForChoice
            /// `progress` is nil when it cannot be measured.
            case running(progress: Double?)
            case done
            case failed(String)
            case cancelled
            case skipped
        }

        let id = UUID()
        var title: String
        var state: State
        var isTransfer = false
        var transferRate: Double?
        var transferETA: TimeInterval?
        /// Where a finished download landed, for "Show in Finder".
        var localURL: URL?
    }

    var connectionID: UUID? { connection?.id }
    func fileConflictChanged(_ pending: Bool) { connection?.hasFileConflict = pending }
    var notificationHost: String { connection?.fileAccessTitle ?? connection?.title ?? "" }

    private(set) var path: String? {
        didSet { if path != oldValue && !nameFilter.isEmpty { nameFilter = "" } }
    }
    // Keep an unavailable workspace folder for Retry, never as a transfer target.
    private var restoringDirectory: String?
    var displayedPath: String? { path ?? restoringDirectory }
    private var acceptsDownloads: Bool { isLocal && !stopped && !isLoading && problem == nil }
    var downloadDestination: String? { acceptsDownloads ? path : nil }
    private(set) var files: [RemoteFile] = [] {
        didSet { updateVisibleFiles() }
    }
    private(set) var isLoading = false
    private(set) var problem: String?
    private(set) var activities: [Activity] = []
    var showHidden = false {
        didSet { updateVisibleFiles() }
    }
    var sortField: SortField = .name {
        didSet { updateVisibleFiles() }
    }
    var sortAscending = true {
        didSet { updateVisibleFiles() }
    }
    var nameFilter = "" {
        didSet { applyNameFilter() }
    }
    var searchFocusRequested = false
    struct SearchReveal: Equatable {
        let id = UUID()
        let path: String
    }

    private(set) var searchReveal: SearchReveal?

    var canSearchFiles: Bool { path != nil }

    var listStyle: ListStyle?
    var horizontalScrolling = false
    var metadataColumns = Set(SortField.metadata)
    var columnWidths: [SortField: CGFloat] = [:]
    var selection: String?
    var selectedPaths: Set<String> = []
    @ObservationIgnored private var selectionAnchor: String?

    func sort(by field: SortField) {
        if sortField == field {
            sortAscending.toggle()
        } else {
            sortField = field
        }
    }

    func select(_ file: RemoteFile, modifiers: NSEvent.ModifierFlags = []) {
        let path = file.path
        if modifiers.contains(.shift), let anchor = selectionAnchor,
           let first = visibleFiles.firstIndex(where: { $0.path == anchor }),
           let last = visibleFiles.firstIndex(where: { $0.path == path }) {
            selectedPaths = Set(visibleFiles[min(first, last)...max(first, last)].map(\.path))
        } else if modifiers.contains(.command) {
            if selectedPaths.contains(path) { selectedPaths.remove(path) }
            else { selectedPaths.insert(path) }
            selectionAnchor = selectedPaths.contains(path) ? path : selectedPaths.first
        } else {
            selectedPaths = [path]
            selectionAnchor = path
        }
        selection = selectedPaths.contains(path) ? path : selectedPaths.first
    }

    func selectForContextMenu(_ file: RemoteFile) {
        if !selectedPaths.contains(file.path) { select(file) }
    }

    func clearSelection() {
        selection = nil
        selectedPaths = []
        selectionAnchor = nil
    }

    /// What the list shows. Stored, not computed: sorting a big folder with
    /// `localizedStandardCompare` on every read cost two full sorts per
    /// render — each click, each progress tick.
    private(set) var visibleFiles: [RemoteFile] = []
    @ObservationIgnored private var sortedFiles: [RemoteFile] = []

    var searchTerm: String { nameFilter.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isFilteringByName: Bool { !searchTerm.isEmpty }

    var hasHiddenContents: Bool {
        let local = isLocal
        return files.contains { file in
            file.isHidden && (!local || (file.name != ".DS_Store" && file.name != ".localized"))
        }
    }

    private func updateVisibleFiles() {
        sortedFiles = Self.sortedForDisplay(files, showHidden: showHidden,
                                           by: sortField, ascending: sortAscending)
        applyNameFilter()
    }

    private func applyNameFilter() {
        let term = searchTerm
        guard !term.isEmpty else {
            visibleFiles = sortedFiles
            return
        }
        visibleFiles = sortedFiles.filter { $0.name.localizedStandardContains(term) }
        guard selection != nil || !selectedPaths.isEmpty else { return }
        let visiblePaths = Set(visibleFiles.map(\.path))
        selectedPaths.formIntersection(visiblePaths)
        if let selection, !visiblePaths.contains(selection) { self.selection = selectedPaths.first }
        if let selectionAnchor, !visiblePaths.contains(selectionAnchor) { self.selectionAnchor = nil }
    }

    static func sortedForDisplay(_ files: [RemoteFile], showHidden: Bool,
                                 by field: SortField = .name, ascending: Bool = true) -> [RemoteFile] {
        let shown = showHidden ? files : files.filter { !$0.isHidden }
        // Folders first, as in Finder's list view with "Keep folders on top".
        return shown.sorted { lhs, rhs in
            let lhsFolder = lhs.kind == .directory, rhsFolder = rhs.kind == .directory
            if lhsFolder != rhsFolder { return lhsFolder }
            switch field {
            case .name:
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == (ascending ? .orderedAscending : .orderedDescending)
            case .size:
                // An SFTP directory's listed size is not its total content size.
                if !lhsFolder, lhs.size != rhs.size { return ascending ? lhs.size < rhs.size : lhs.size > rhs.size }
            case .modified:
                switch (lhs.modified, rhs.modified) {
                case let (left?, right?) where left != right:
                    return ascending ? left < right : left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            case .permissions, .owner, .group:
                let left = field.metadataValue(for: lhs)
                let right = field.metadataValue(for: rhs)
                if left.isEmpty != right.isEmpty { return !left.isEmpty }
                let order = left.localizedStandardCompare(right)
                if order != .orderedSame {
                    return order == (ascending ? .orderedAscending : .orderedDescending)
                }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    @ObservationIgnored private weak var connection: Connection?
    private let localSource: LocalFiles?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Waits between tries while the terminal is still logging in: 1, 2, 4,
    /// then 5 s. It sat at 1 s forever, a `sftp` launch a second for as long
    /// as a password prompt went unanswered.
    @ObservationIgnored private var retryDelay: Duration = .seconds(1)
    @ObservationIgnored private var edits: [String: RemoteEdit] = [:]
    struct S3Save: Identifiable {
        let id: UUID
        let remote: String
        let uri: String
        let local: URL
        fileprivate let contents: SHA256Digest
    }
    private var s3Saves: [S3Save] = []
    var pendingS3Save: S3Save? { s3Saves.first }
    @ObservationIgnored private var loadRequest = UUID()
    @ObservationIgnored private(set) var stopped = false
    @ObservationIgnored private var checkingPaste: Task<Void, Never>?
    @ObservationIgnored private var clipboardSelection: RemoteSelection?
    var pendingRelay: RemotePaste?
    var linkBatch: PresignedLinks?
    @ObservationIgnored private var copyRequest = UUID()
    private(set) var sourceRevision = UUID()
    @ObservationIgnored private var remoteDrag: (token: UUID, files: [RemoteFile])?
    @ObservationIgnored private(set) lazy var transfers = FileTransferQueue(browser: self)
    /// Tests use a private pasteboard; the app uses the normal Finder clipboard.
    @ObservationIgnored var pasteboard: NSPasteboard = .general
    /// Clipboard files must outlive a tab: Finder may paste after it closes.
    static let clipboardDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("termstead-file-clipboard-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    @ObservationIgnored private var pendingSaves: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    // Keep an unsent edit at its original URL, even across a quit. A Mac editor
    // may still have the document open when the connection disappears.
    static let editsDirectory = SessionPersistence.defaultURL.deletingLastPathComponent()
        .appendingPathComponent("SFTP Edits", isDirectory: true)
    @ObservationIgnored var editDirectory = FileBrowser.editsDirectory
    @ObservationIgnored var openDocument: @MainActor (URL) -> Void = RemoteEdit.open

    /// Overridable for tests; the real one belongs to the tab.
    @ObservationIgnored var clientOverride: (any FileSource)?
    var client: (any FileSource)? { clientOverride ?? localSource ?? connection?.files }
    var transferClient: (any FileSource)? {
        if let connection, !connection.isLocalShell {
            let access = connection.kind == .vnc ? connection.fileAccess : connection
            guard access?.isLoggedIn == true else { return nil }
        }
        return client
    }
    var isS3: Bool { connection?.kind == .s3 || clientOverride is S3Client }
    var atBucketList: Bool { path == "/" && (client as? S3Client)?.showsBuckets == true }
    var isReadOnly: Bool { (client as? S3Client)?.signer.options.isAnonymous == true }
    var canUpload: Bool { path != nil && !atBucketList && !isReadOnly }
    func s3URI(_ file: RemoteFile) -> String? {
        guard let storage = client as? S3Client, let target = try? storage.resolve(file.path) else { return nil }
        return "s3://" + target.bucket + "/" + target.key + ((file.kind == .directory || file.path.hasSuffix("/")) && !target.key.isEmpty ? "/" : "")
    }
    var canFollowTerminal: Bool { localSource == nil && !isS3 && connection?.kind != .sftp }
    /// This Mac's files, for a local terminal.
    var isLocal: Bool { client?.isLocal ?? connection?.isLocalShell ?? false }

    /// Where downloads go.
    @ObservationIgnored var downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory,
                                                                          in: .userDomainMask)[0]

    init(connection: Connection?) {
        self.connection = connection
        localSource = nil
    }

    init(localFiles: LocalFiles) {
        localSource = localFiles
    }

    // MARK: - Browsing

    /// Go wherever the terminal goes, as MobaXterm's "Follow terminal folder".
    /// One setting for every tab.
    var followsTerminal = UserDefaults.standard.object(forKey: "files.followTerminal") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(followsTerminal, forKey: "files.followTerminal")
            if followsTerminal { Task { await followTerminal() } }
        }
    }
    /// Set by the panel: nothing is asked of the server while nobody looks.
    @ObservationIgnored var isShown = false
    @ObservationIgnored private var follow: Task<Void, Never>?
    @ObservationIgnored private var terminalMovedWhileHidden = false

    /// Keep each tab's browsed directory when its panel comes back.
    /// Catch up with the shell only when input may have changed its directory.
    func start() {
        guard !stopped, !isLoading else { return }
        retryDelay = .seconds(1)
        if localSource != nil {
            refresh()
        } else if path == nil {
            Task { await loadFirstFolder() }
        } else if terminalMovedWhileHidden {
            terminalMovedWhileHidden = false
            Task { await followTerminal() }
        }
    }

    /// A VNC tab may switch SSH accounts while its file browser stays open.
    func sourceChanged() {
        resetClipboardActions()
        sourceRevision = UUID()
        stopEditing()
        transfers.sourceChanged()
    }

    func resetForNewSource() {
        searchReveal = nil
        remoteDrag = nil
        retry?.cancel()
        follow?.cancel()
        terminalMovedWhileHidden = false
        loadRequest = UUID()
        isLoading = false
        path = nil
        files = []
        clearSelection()
        problem = nil
        if isShown { start() }
    }

    private func loadFirstFolder() async {
        guard !stopped, !Task.isCancelled else { return }
        let request = beginLoad()
        defer { if request == loadRequest { isLoading = false } }
        let directory: String?
        if let remembered = connection?.initialFileDirectory {
            directory = remembered
        } else if canFollowTerminal && followsTerminal {
            directory = await client?.terminalDirectory()
        } else { directory = nil }
        guard isCurrent(request) else { return }
        await load(directory, request: request)
    }

    /// Loads a folder before the panel is shown, so that it opens on files
    /// rather than on a wait. False when there is nothing to show: a server
    /// without SFTP — a switch, a router — or a connection already gone.
    func loadAfterLogin() async -> Bool {
        if let path { await load(path) } else { await loadFirstFolder() }
        return problem == nil && path != nil
    }

    /// Return was pressed in the terminal; a `cd` may have run.
    func terminalMayHaveMoved() {
        guard canFollowTerminal, followsTerminal else { return }
        guard isShown else {
            terminalMovedWhileHidden = true
            return
        }
        terminalMovedWhileHidden = false
        follow?.cancel()
        follow = Task { [weak self] in
            // The shell runs the line after Return arrives; give it a moment.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await self?.followTerminal()
        }
    }

    private func followTerminal() async {
        guard !stopped, !Task.isCancelled else { return }
        let request = loadRequest
        guard canFollowTerminal, followsTerminal, let client, let directory = await client.terminalDirectory(),
              isCurrent(request), followsTerminal, directory != path else { return }
        await load(directory)
    }

    /// The local SFTP panel is shared. Invalidate the previous listing before
    /// the first suspension, even when the new folder takes a while to open.
    func restoreLocalDirectory(_ directory: String?) {
        guard localSource != nil, !stopped else { return }
        sourceRevision = UUID()
        restoringDirectory = directory
        path = nil
        files = []
        clearSelection()
        problem = nil
        let request = beginLoad()
        guard directory != nil || isShown else {
            isLoading = false
            return
        }
        Task { await load(directory, request: request) }
    }

    private func navigate(to directory: String?) {
        guard !stopped else { return }
        let request = beginLoad()
        Task { await load(directory, request: request) }
    }

    func refresh() { navigate(to: displayedPath) }
    func goUp() { if let path { navigate(to: RemotePath.parent(of: path)) } }
    func goHome() { navigate(to: nil) }
    func go(to path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        navigate(to: trimmed)
    }

    func revealSearchResult(_ file: RemoteFile) async {
        guard !stopped, !Task.isCancelled else { return }
        let parent = RemotePath.parent(of: file.path)
        if file.kind != .directory, path == parent, let match = visibleFiles.first(where: { $0.path == file.path }) {
            selectSearchResult(match)
            return
        }
        let folder = file.kind == .directory ? file.path : parent
        let request = beginLoad()
        await load(folder, request: request)
        if file.kind != .directory, isCurrent(request), path == folder, problem == nil,
           let match = visibleFiles.first(where: { $0.path == file.path }) {
            selectSearchResult(match)
        }
    }

    private func selectSearchResult(_ file: RemoteFile) {
        select(file)
        searchReveal = SearchReveal(path: file.path)
    }

    /// `nil` means the home folder.
    func load(_ target: String?) async {
        guard !stopped, !Task.isCancelled else { return }
        await load(target, request: beginLoad())
    }

    private func beginLoad() -> UUID {
        searchReveal = nil
        retry?.cancel()
        retry = nil
        loadRequest = UUID()
        isLoading = true
        return loadRequest
    }

    private func isCurrent(_ request: UUID) -> Bool {
        request == loadRequest && !stopped && !Task.isCancelled
    }

    private func load(_ target: String?, request: UUID) async {
        defer { if request == loadRequest { isLoading = false } }
        guard isCurrent(request) else { return }
        guard let client else {
            problem = "Not connected."
            return
        }
        do {
            let directory: String
            if let target { directory = target } else { directory = try await client.home() }
            guard isCurrent(request) else { return }
            let listing = try await client.list(directory)
            guard isCurrent(request) else { return }
            path = listing.path
            restoringDirectory = nil
            connection?.initialFileDirectory = nil
            files = listing.files
            problem = nil
            retryDelay = .seconds(1)
            if let selection, !files.contains(where: { $0.path == selection }) { self.selection = nil }
            selectedPaths.formIntersection(Set(files.map(\.path)))
            if let selectionAnchor, !selectedPaths.contains(selectionAnchor) { self.selectionAnchor = nil }
        } catch SFTPError.notReady {
            guard isCurrent(request) else { return }
            // The terminal is still logging in — a password prompt, say.
            // Check again shortly rather than making the user press Refresh.
            problem = SFTPError.notReady.description
            // Only while someone is looking; showing the panel starts over.
            guard isShown else { return }
            let delay = retryDelay
            retryDelay = min(retryDelay * 2, .seconds(5))
            retry = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, isCurrent(request), isShown else { return }
                // Do not cancel this task when load starts its next request.
                retry = nil
                await load(target)
            }
        } catch {
            guard isCurrent(request) else { return }
            problem = (error as? SFTPError)?.description ?? error.localizedDescription
        }
    }

    /// Double-click opens a folder in the panel or a file in its Mac app.
    func open(_ file: RemoteFile) {
        let revision = sourceRevision
        Task {
            guard !stopped, revision == sourceRevision else { return }
            switch file.kind {
            case .directory:
                await load(file.path)
            case .symlink:
                let isDirectory = await client?.isDirectory(file.path) ?? false
                guard !stopped, revision == sourceRevision else { return }
                if isDirectory {
                    await load(file.path)
                } else {
                    await edit(file)
                }
            case .file:
                await edit(file)
            }
        }
    }

    // MARK: - Changes

    func makeDirectory(named name: String) {
        guard !isReadOnly, !atBucketList, let path, let client, let name = Self.validName(name) else { return }
        // S3 allows both a key and a prefix of the same name. The browser
        // cannot distinguish those two entries by path.
        if isS3 && files.contains(where: { $0.name == name }) {
            _ = addActivity("New folder “\(name)”", state: .failed("An item with that name already exists."))
            return
        }
        let currentListing = loadRequest
        let revision = sourceRevision
        Task {
            guard !stopped, revision == sourceRevision else { return }
            let newPath = RemotePath.join(path, name)
            let created = await perform("New folder “\(name)”") { try await client.makeDirectory(newPath) }
            guard created, revision == sourceRevision, isCurrent(currentListing), self.path == path, !isLoading else { return }
            let refresh = beginLoad()
            await load(path, request: refresh)
            if isCurrent(refresh), let folder = visibleFiles.first(where: { $0.path == newPath }) {
                select(folder)
            }
        }
    }

    func rename(_ file: RemoteFile, to name: String) {
        guard !isReadOnly, let client, let name = Self.validName(name), name != file.name else { return }
        let parent = isS3 && file.kind == .file && file.path.hasSuffix("/") ? String(file.path.dropLast()) : RemotePath.parent(of: file.path)
        let target = RemotePath.join(parent, name)
        let listing = loadRequest
        Task {
            let renamed = await perform("Rename to “\(name)”") {
                if let storage = client as? S3Client { try await storage.copy(file, to: target, move: true) }
                else { try await client.rename(file.path, to: target) }
            }
            guard isCurrent(listing) else { return }
            let refresh = beginLoad()
            await load(path, request: refresh)
            if renamed && isCurrent(refresh) { selection = target }
        }
    }

    func copyOnServer(_ files: [RemoteFile], to destination: String, move: Bool) {
        guard !isReadOnly, let storage = transferClient as? S3Client, !atBucketList, !files.isEmpty else { return }
        let directory = path
        let revision = sourceRevision
        Task {
            for file in files {
                guard !stopped, revision == sourceRevision else { return }
                let verb = move ? "Move" : "Copy"
                await perform("\(verb) “\(file.name)”") {
                    let target = files.count == 1 && !destination.hasSuffix("/")
                        ? destination : RemotePath.join(destination, file.name)
                    try await storage.copy(file, to: target, move: move)
                }
            }
            if revision == sourceRevision, path == directory, !isLoading { await load(directory) }
        }
    }

    func canMove(_ files: [RemoteFile], into folder: String) -> Bool {
        !isReadOnly && !atBucketList && !stopped && transferClient != nil && !files.isEmpty && files.allSatisfy { file in
            let source = file.path.hasSuffix("/") ? String(file.path.dropLast()) : file.path
            return RemotePath.parent(of: source) != folder &&
                source != folder && !folder.hasPrefix(source + "/")
        }
    }

    @discardableResult
    func move(_ files: [RemoteFile], into folder: String) -> Bool {
        guard canMove(files, into: folder), let client = transferClient else { return false }
        if isS3 {
            copyOnServer(files, to: folder.hasSuffix("/") ? folder : folder + "/", move: true)
            return true
        }
        let directory = path
        let revision = sourceRevision
        Task {
            for file in files {
                // A workspace switch changes the Mac panel's listing, but an
                // ongoing local move still has the same source and destination.
                guard !stopped, localSource != nil || revision == sourceRevision else { return }
                await perform("Move “\(file.name)”") {
                    try await client.rename(file.path, to: RemotePath.join(folder, file.name))
                }
            }
            if revision == sourceRevision, path == directory, !isLoading { await load(directory) }
        }
        return true
    }

    func delete(_ files: [RemoteFile]) {
        guard !isReadOnly, !atBucketList, let client, !files.isEmpty else { return }
        let directory = path
        Task {
            for file in files {
                await perform("Delete “\(file.name)”") {
                    if file.kind == .directory {
                        try await client.removeDirectory(file.path)
                    } else if let storage = client as? S3Client {
                        try await storage.removeUnchanged(storage.storedObject(file))
                    } else {
                        try await client.removeFile(file.path)
                    }
                }
            }
            if path == directory, !isLoading { await load(directory) }
        }
    }

    /// A slash would make it a path, and `.`/`..` are not names at all.
    static func validName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else { return nil }
        return trimmed
    }

    // MARK: - Transfers

    var selectedFile: RemoteFile? {
        guard let selection else { return nil }
        return files.first { $0.path == selection }
    }

    var selectedFiles: [RemoteFile] {
        guard !selectedPaths.isEmpty else {
            guard let selection, let file = visibleFiles.first(where: { $0.path == selection }) else { return [] }
            return [file]
        }
        return visibleFiles.filter { selectedPaths.contains($0.path) }
    }

    var hasSelectedFiles: Bool {
        if selectedPaths.isEmpty {
            guard let selection else { return false }
            return visibleFiles.contains { $0.path == selection }
        }
        return visibleFiles.contains { selectedPaths.contains($0.path) }
    }

    func filesForAction(on file: RemoteFile) -> [RemoteFile] {
        let selected = selectedFiles
        return selected.contains(where: { $0.path == file.path }) ? selected : [file]
    }

    func beginRemoteDrag(_ files: [RemoteFile]) -> RemoteFileDragReference? {
        guard !stopped, let connection, !files.isEmpty,
              files.allSatisfy({ Self.validName($0.name) != nil && !$0.name.utf8.contains(0) }) else { return nil }
        let token = UUID()
        remoteDrag = (token, files)
        return RemoteFileDragReference(connectionID: connection.id, token: token)
    }

    func downloadDrag(_ reference: RemoteFileDragReference, into local: FileBrowser, directory: String) -> Bool {
        guard reference.connectionID == connection?.id, let remoteDrag, remoteDrag.token == reference.token,
              !stopped, local.downloadDestination != nil else { return false }
        self.remoteDrag = nil
        download(remoteDrag.files, into: local, directory: directory)
        return true
    }

    enum LinkLifetime: String, CaseIterable {
        case quarterHour = "15 minutes"
        case hour = "1 hour"
        case day = "24 hours"
        case week = "7 days"

        var seconds: Int {
            switch self {
            case .quarterHour: 900
            case .hour: 3600
            case .day: 86_400
            case .week: 604_800
            }
        }
    }

    func copyPresignedURL(for file: RemoteFile, lifetime: LinkLifetime) {
        guard !stopped, file.kind == .file, let storage = transferClient as? S3Client else { return }
        guard let url = try? storage.presignedDownloadURL(for: file, expiresIn: lifetime.seconds) else {
            _ = addActivity("Copy Presigned URL", state: .failed("Couldn’t create the download link."))
            return
        }
        publishLinks(url.absoluteString, count: 1, lifetime: lifetime)
    }

    func copyPresignedURLs(for files: [RemoteFile], lifetime: LinkLifetime) {
        guard !atBucketList, !stopped, transferClient is S3Client, !files.isEmpty else { return }
        if files.count == 1, files[0].kind == .file {
            copyPresignedURL(for: files[0], lifetime: lifetime)
        } else {
            linkBatch = PresignedLinks(files, lifetime: lifetime, change: pasteboard.changeCount)
        }
    }

    func publishLinks(_ links: String, count: Int, lifetime: LinkLifetime) {
        // Keep bearer links out of clipboard history and automatic remote sync
        // in clients that honor these pasteboard markers.
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setString(links, forType: .string) else { return }
        copyRequest = UUID()
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            _ = addActivity("Copy Presigned URLs", state: .failed("Couldn’t copy the download links."))
            return
        }
        let title = count == 1 ? "Presigned URL copied" : "\(count) presigned URLs copied"
        let id = addActivity("\(title) · \(lifetime.rawValue)", state: .done)
        completeActivity(id, state: .done, result: nil)
    }

    func resetClipboardActions() {
        clipboardSelection = nil
        checkingPaste?.cancel()
        checkingPaste = nil
        pendingRelay = nil
        linkBatch = nil
        copyRequest = UUID()
    }

    func copySelected(forFinder: Bool = false) {
        let files = selectedFiles
        guard !atBucketList, !stopped, !files.isEmpty else { return }
        if isLocal || forFinder {
            Task { await copyToClipboard(files) }
            return
        }
        rememberSelection(files, cut: false)
    }

    func cutSelected() {
        guard !isReadOnly, !isLocal, !stopped, !atBucketList else { return }
        rememberSelection(selectedFiles, cut: true)
    }

    private func rememberSelection(_ files: [RemoteFile], cut: Bool) {
        guard !files.isEmpty else { return }
        guard transferClient != nil, files.allSatisfy({ $0.kind != .symlink }) else {
            _ = addActivity(cut ? "Cut" : "Copy", state: .failed("Select connected files or folders without symbolic links."))
            return
        }
        copyRequest = UUID()
        clipboardSelection = RemoteSelection.publish(files, from: self, cut: cut)
    }

    @discardableResult
    func cancelCut() -> Bool {
        guard let selection = clipboardSelection, selection.isCut,
              RemoteSelection.read(pasteboard) === selection else { return false }
        clipboardSelection = nil
        pasteboard.clearContents()
        return true
    }

    func copyToClipboard(_ file: RemoteFile) async {
        await copyToClipboard([file])
    }

    func copyToClipboard(_ files: [RemoteFile]) async {
        guard !files.isEmpty else { return }
        guard let client, !stopped else { return }
        copyRequest = UUID()
        let request = copyRequest
        let change = pasteboard.changeCount
        if client.isLocal {
            pasteboard.clearContents()
            pasteboard.writeObjects(files.map { URL(fileURLWithPath: $0.path) as NSURL })
            return
        }
        guard files.allSatisfy({ Self.validName($0.name) == $0.name && $0.kind != .symlink }) else {
            activities.append(Activity(title: "Copy", state: .failed("Symbolic links and invalid file names cannot be copied to Finder.")))
            return
        }
        let folder = Self.clipboardDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            activities.append(Activity(title: "Copy", state: .failed(error.localizedDescription)))
            return
        }
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: folder) } }
        for file in files {
            let ready = await perform("Copy “\(file.name)”", isTransfer: true, expectedSize: file.kind == .file ? file.size : nil,
                                      growing: folder.appendingPathComponent(file.name)) {
                try await client.download(file.path, recursive: file.kind == .directory, to: folder, as: file.name)
            }
            guard ready, !stopped, request == copyRequest else { return }
        }
        guard pasteboard.changeCount == change else {
            activities.append(Activity(title: "Copy", state: .failed("Clipboard changed before download finished. Copy again.")))
            return
        }
        pasteboard.clearContents()
        published = pasteboard.writeObjects(files.map { folder.appendingPathComponent($0.name) as NSURL })
    }

    func paste(into directory: String? = nil, move: Bool = false) {
        guard !isReadOnly, !stopped else { return }
        if pasteboard.types?.contains(RemoteSelection.type) == true {
            guard let folder = directory ?? path, !atBucketList || folder != "/" else { return }
            guard let selection = RemoteSelection.read(pasteboard), let source = selection.origin,
                  selection.client != nil, transferClient != nil else {
                _ = addActivity("Paste", state: .failed("Reconnect and copy the selection again."))
                return
            }
            let move = move || selection.isCut
            if move && source !== self {
                _ = addActivity("Move", state: .failed("Move within the original connection. Use Copy to transfer between connections."))
                return
            }
            if move && !canMove(selection.files, into: folder) {
                _ = addActivity("Move", state: .failed("Choose a different folder in the original connection."))
                return
            }
            if source === self, selection.files.contains(where: {
                $0.kind == .directory && ($0.path == folder || folder.hasPrefix(RemotePath.join($0.path, "")))
            }) {
                _ = addActivity("Paste", state: .failed("Choose a destination outside the source folder."))
                return
            }
            if isLocal {
                source.download(selection.files, into: self, directory: folder)
                return
            }
            let request = RemotePaste(selection: selection, folder: folder, revision: sourceRevision, move: move)
            checkingPaste?.cancel()
            if !request.canCopyDirectly(to: self) {
                pendingRelay = request
            } else if !move, let sftp = transferClient as? SFTPClient {
                checkingPaste = Task { [weak self] in
                    do {
                        let supported = try await SFTPStream.supportsCopy(sftp)
                        guard let self, !Task.isCancelled, self.sourceRevision == request.revision else { return }
                        if supported { self.transfers.paste(request, relay: false) }
                        else { self.pendingRelay = request }
                    } catch {
                        guard !Task.isCancelled else { return }
                        _ = self?.addActivity("Paste", state: .failed("Couldn’t check server copy support. Check the connection."))
                    }
                }
            } else {
                transfers.paste(request, relay: false)
                // The queue now owns the move, including conflict handling and retries.
                if selection.isCut { cancelCut() }
            }
            return
        }
        guard !move else {
            _ = addActivity("Move", state: .failed("Copy items in this remote connection first."))
            return
        }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            activities.append(Activity(title: "Paste", state: .failed("Copy files in Termstead or Finder first.")))
            return
        }
        upload(urls, into: directory)
    }

    static func cleanClipboardFiles() {
        try? FileManager.default.removeItem(at: clipboardDirectory)
    }

    func changePermissions(of file: RemoteFile, to mode: UInt16) {
        guard mode <= 0o7777, file.kind != .symlink, file.path != "/", !stopped,
              let source = transferClient else { return }
        let revision = sourceRevision
        Task {
            guard !stopped, revision == sourceRevision else { return }
            let saved = await perform("Change permissions for “\(file.name)”") {
                if let remote = source as? SFTPClient {
                    let entries = try await remote.list(RemotePath.parent(of: file.path)).files
                    guard entries.contains(where: { $0.path == file.path && $0.kind == file.kind }) else {
                        throw SFTPError.failed("The file has changed. Refresh the folder and try again.")
                    }
                    guard self.sourceRevision == revision, !self.stopped else { throw CancellationError() }
                    _ = try await remote.run(["chmod \(String(mode, radix: 8)) \(SFTPClient.quote(file.path))"])
                } else if source.isLocal {
                    try await BlockingWork.run {
                        guard fchmodat(AT_FDCWD, file.path, mode, AT_SYMLINK_NOFOLLOW) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                    }
                }
            }
            if saved, revision == sourceRevision, !stopped { refresh() }
        }
    }

    func download(_ file: RemoteFile) {
        downloadToDownloads([file])
    }

    func downloadToDownloads(_ files: [RemoteFile], refresh local: FileBrowser? = nil) {
        transfers.download(files, to: downloadsDirectory, refresh: local === self ? nil : local)
    }

    func download(_ files: [RemoteFile], into local: FileBrowser, directory: String? = nil) {
        guard local.acceptsDownloads, let path = directory ?? local.path else {
            if isS3 {
                _ = addActivity("Download", state: .failed("Open a local folder before downloading."))
            }
            return
        }
        transfers.download(files, to: URL(fileURLWithPath: path, isDirectory: true), refresh: local)
    }

    /// Files and folders dropped from Finder or picked with Upload.
    func upload(_ urls: [URL], into directory: String? = nil) {
        guard !isReadOnly, let destination = directory ?? path, !atBucketList || destination != "/" else { return }
        transfers.upload(urls, to: destination)
    }

    /// Runs one operation with a line in the activity strip; says whether it worked.
    @discardableResult
    private func perform(_ title: String, isTransfer: Bool = false, expectedSize: Int64? = nil, growing: URL? = nil,
                         result: URL? = nil, recovering localCopy: URL? = nil,
                         _ work: @escaping () async throws -> Void) async -> Bool {
        let id = addActivity(title, state: .running(progress: expectedSize == nil ? nil : 0), isTransfer: isTransfer)
        // `sftp` only draws a progress bar on a terminal, so a download's
        // progress is read off the file growing on disk instead.
        var watcher: Task<Void, Never>?
        if let expectedSize, expectedSize > 0, let growing {
            watcher = Task { [weak self] in
                var shown = -1
                while !Task.isCancelled {
                    let size = (try? FileManager.default.attributesOfItem(atPath: growing.path)[.size] as? Int64) ?? 0
                    let progress = min(1, Double(size) / Double(expectedSize))
                    // Written only when the whole percent moves: each write
                    // re-renders the panel, and a stalled transfer used to do
                    // it five times a second for nothing.
                    let percent = Int(progress * 100)
                    if percent != shown {
                        shown = percent
                        self?.updateActivity(id) { $0.state = .running(progress: progress) }
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        do {
            try await work()
            watcher?.cancel()
            completeActivity(id, state: .done, result: result)
            return true
        } catch {
            watcher?.cancel()
            let message = (error as? SFTPError)?.description ?? error.localizedDescription
            updateActivity(id) {
                $0.state = .failed(message)
                $0.localURL = localCopy
            }
            return false
        }
    }

    func addActivity(_ title: String, state: Activity.State, isTransfer: Bool = false) -> UUID {
        let activity = Activity(title: title, state: state, isTransfer: isTransfer)
        activities.append(activity)
        return activity.id
    }

    func completeActivity(_ id: UUID, state: Activity.State, result: URL?) {
        updateActivity(id) { $0.state = state; $0.localURL = result }
        if state == .done || state == .skipped {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(result == nil ? 3 : 8))
                // Keep recent results visible in the SFTP queue during reconnect.
                guard let self, connection?.kind.isFileBrowser != true || connection?.isLoggedIn == true else { return }
                dismiss(id)
            }
        }
    }

    func updateActivity(_ id: UUID, _ change: (inout Activity) -> Void) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        var updated = activities[index]
        change(&updated)
        if updated != activities[index] { activities[index] = updated }
    }

    func dismiss(_ id: UUID) {
        transfers.forget(id)
        activities.removeAll { $0.id == id }
    }

    static func freeName(_ name: String, in directory: URL) -> String {
        freeName(name) { candidate in
            let path = directory.appendingPathComponent(candidate).path
            return FileManager.default.fileExists(atPath: path)
                || (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
        }
    }

    static func freeName(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for index in 2... {
            let candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            if !isTaken(candidate) { return candidate }
        }
        return name
    }

    // MARK: - Open and edit

    /// Open a private working copy. S3 writes require approval for each revision.
    private func edit(_ file: RemoteFile) async {
        guard let client else { return }
        let revision = sourceRevision
        if client.isLocal {
            // Already on this Mac: opened where it is, nothing to send back.
            openDocument(URL(fileURLWithPath: file.path))
            return
        }
        if let existing = edits[file.path] {
            openDocument(existing.local)
            return
        }
        // One folder per remote file, so two `config`s from different
        // directories do not collide.
        let folder = editDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            activities.append(Activity(title: "Open “\(file.name)”", state: .failed(error.localizedDescription)))
            return
        }
        let local = folder.appendingPathComponent(file.name)
        var originalContents: SHA256Digest?
        var s3File: RemoteFile?
        let succeeded = await perform("Open “\(file.name)”", expectedSize: file.size, growing: local) {
            if let storage = client as? S3Client {
                var opened = file
                opened.eTag = try await storage.fetch(file.path, recursive: false, to: folder, as: file.name, progress: nil)
                s3File = opened
            } else {
                try await client.download(file.path, recursive: false, to: folder, as: file.name)
            }
            originalContents = try await SFTPClient.contentDigest(of: local)
        }
        guard succeeded, let originalContents, !stopped, revision == sourceRevision else {
            try? FileManager.default.removeItem(at: folder)
            return
        }
        if let existing = edits[file.path] {
            try? FileManager.default.removeItem(at: folder)
            openDocument(existing.local)
            return
        }
        let edit = RemoteEdit(local: local, remote: file.path, serverContents: originalContents) { [weak self] in
            guard let self, self.sourceRevision == revision else { return }
            self.saveBack(file.name, local: local, remote: file.path)
        }
        edit.s3File = s3File
        edits[file.path] = edit
        openDocument(local)
    }

    func sourceReady() {
        transfers.sourceReady()
        for edit in edits.values where edit.needsUpload && edit.s3File == nil {
            saveBack(edit.local.lastPathComponent, local: edit.local, remote: edit.remote)
        }
    }

    func saveBack(_ name: String, local: URL, remote: String) {
        guard !isReadOnly else { return }
        enqueueSave(name, local: local, remote: remote, approved: nil)
    }

    func resolveS3Save(_ save: S3Save, replace: Bool) {
        guard let edit = edits[save.remote], edit.unsentSave == save.id,
              s3Saves.first?.id == save.id else { return }
        s3Saves.removeFirst()
        if replace {
            enqueueSave(save.local.lastPathComponent, local: save.local, remote: save.remote, approved: save.contents)
        } else {
            // Keep the dirty flag so closing the tab preserves the local document.
            let id = addActivity("Kept “\(save.local.lastPathComponent)” on this Mac", state: .done)
            completeActivity(id, state: .done, result: save.local)
        }
    }

    private func enqueueSave(_ name: String, local: URL, remote: String, approved: SHA256Digest?) {
        guard !stopped else { return }
        let edit = edits[remote]
        let id = UUID()
        edit?.unsentSave = id
        s3Saves.removeAll { $0.remote == remote }
        let title = "Save “\(name)” to the server"
        if edit != nil { activities.removeAll { $0.localURL == local && $0.title == title } }
        guard let client = transferClient else {
            activities.append(Activity(title: title,
                state: .failed("Offline. Saved locally. Will retry on reconnect."), localURL: local))
            return
        }
        let previous = pendingSaves[remote]?.task
        let revision = sourceRevision
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, !stopped, revision == sourceRevision else { return }
            defer { if pendingSaves[remote]?.id == id { pendingSaves[remote] = nil } }
            if let edit, let file = edit.s3File, approved == nil {
                guard edit.unsentSave == id else { return }
                do {
                    let contents = try await SFTPClient.contentDigest(of: local)
                    guard !Task.isCancelled, edit.unsentSave == id, let uri = s3URI(file) else { return }
                    if contents == edit.serverContents {
                        edit.unsentSave = nil
                    } else {
                        s3Saves.append(S3Save(id: id, remote: remote, uri: uri, local: local, contents: contents))
                    }
                } catch {
                    guard !Task.isCancelled, edit.unsentSave == id else { return }
                    activities.append(Activity(title: title, state: .failed(error.localizedDescription), localURL: local))
                }
                return
            }
            let snapshot = local.deletingLastPathComponent().appendingPathComponent(".upload-\(id)")
            let saved = await perform(title, recovering: local) {
                // Editors can replace the local file while sftp is reading it.
                // Each upload gets an immutable copy, and the next upload waits
                // for this one before reading the latest saved contents.
                defer { try? FileManager.default.removeItem(at: snapshot) }
                try Task.checkCancellation()
                try await BlockingWork.run { try FileManager.default.copyItem(at: local, to: snapshot) }
                try Task.checkCancellation()
                if let edit {
                    let contents = try await SFTPClient.contentDigest(of: snapshot)
                    try Task.checkCancellation()
                    guard self.sourceRevision == revision, !self.stopped else { throw CancellationError() }
                    if contents == edit.serverContents { return }
                    if var file = edit.s3File {
                        guard let storage = client as? S3Client else { throw SFTPError.notReady }
                        guard contents == approved else {
                            throw SFTPError.failed("The local file changed again. The new changes need confirmation.")
                        }
                        file.eTag = try await storage.replaceEditedObject(file, with: snapshot)
                        edit.s3File = file
                        if self.path == RemotePath.parent(of: remote), !self.isLoading, !self.stopped,
                           self.sourceRevision == revision { self.refresh() }
                    } else {
                        try await client.replace(remote, with: snapshot, matching: edit.serverContents)
                    }
                    edit.serverContents = contents
                } else {
                    try await client.replace(remote, with: snapshot)
                }
            }
            if saved, let edit, edit.unsentSave == id {
                edit.unsentSave = nil
                activities.removeAll { $0.localURL == local && $0.title == title }
            }
        }
        pendingSaves[remote] = (id, task)
    }

    /// Stop watching. Only confirmed, unchanged working copies may be removed.
    func stop() {
        resetClipboardActions()
        transfers.stop()
        remoteDrag = nil
        stopped = true
        loadRequest = UUID()
        isLoading = false
        retry?.cancel()
        follow?.cancel()
        stopEditing()
    }

    private func stopEditing() {
        s3Saves.removeAll()
        for save in pendingSaves.values { save.task.cancel() }
        pendingSaves.removeAll()
        for edit in edits.values {
            edit.stop()
            if !edit.needsUpload && !edit.hasUnobservedChanges {
                try? FileManager.default.removeItem(at: edit.local)
                // Never delete other documents the editor may have created here.
                _ = rmdir(edit.local.deletingLastPathComponent().path)
            }
        }
        edits.removeAll()
    }
}

/// A remote file open in a Mac app, watched so each save goes back up.
@MainActor
final class RemoteEdit {
    let local: URL
    let remote: String
    var serverContents: SHA256Digest
    var s3File: RemoteFile?
    private let onSave: () -> Void
    private var source: (any DispatchSourceFileSystemObject)?
    var unsentSave: UUID?
    var needsUpload: Bool { unsentSave != nil }
    private var lastModified: LocalFileVersion?
    private var fileSource: (any DispatchSourceFileSystemObject)?
    var hasUnobservedChanges: Bool {
        guard let stamp = LocalFileVersion(local) else { return true }
        return stamp != lastModified
    }
    private var pending: Task<Void, Never>?

    init(local: URL, remote: String, serverContents: SHA256Digest, onSave: @escaping () -> Void) {
        self.local = local
        self.remote = remote
        self.serverContents = serverContents
        self.onSave = onSave
        lastModified = LocalFileVersion(local)
        watch()
    }

    static func open(_ local: URL) {
        // A file with no app of its own — `nginx.conf`, `.bashrc` — opens as
        // text rather than in the "choose an application" dialog.
        let workspace = NSWorkspace.shared
        if workspace.urlForApplication(toOpen: local) != nil {
            workspace.open(local)
        } else if let textEdit = workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            workspace.open([local], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// Watch the folder for editors that save via an atomic rename.
    private func watch() {
        let descriptor = Darwin.open(local.deletingLastPathComponent().path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.write, .rename, .extend],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.changed() }
        }
        source.setCancelHandler { Darwin.close(descriptor) }
        self.source = source
        source.resume()
        watchFile()
    }

    // In-place writes do not necessarily change the directory. Reattach to
    // the new inode after an editor atomically replaces the document.
    private func watchFile() {
        fileSource?.cancel()
        let descriptor = Darwin.open(local.path, O_EVTONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete], queue: .main)
        watcher.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.changed() }
        }
        watcher.setCancelHandler { Darwin.close(descriptor) }
        fileSource = watcher
        watcher.resume()
    }

    /// Saves arrive as several events (a temporary file, a rename, attributes);
    /// uploading once they settle sends the finished file once.
    private func changed() {
        guard source != nil else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            let modified = LocalFileVersion(self.local)
            guard let modified, modified != self.lastModified else { return }
            if modified.inode != self.lastModified?.inode { self.watchFile() }
            self.lastModified = modified
            self.onSave()
        }
    }

    func stop() {
        pending?.cancel()
        source?.cancel()
        source = nil
        fileSource?.cancel()
        fileSource = nil
    }
}
