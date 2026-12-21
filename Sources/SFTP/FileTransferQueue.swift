import AppKit
import Observation

/// Uploads, downloads and remote pastes share a serial queue per file browser.
@MainActor
@Observable
final class FileTransferQueue {
    enum Choice {
        case skip, replace, keepBoth
    }

    struct Conflict: Identifiable {
        let id: UUID
        let name: String
        let folder: String
        let canReplace: Bool
        fileprivate let existing: RemoteFile
        var offerRelay = false
    }

    private enum Operation {
        case local(LocalTransfer)
        case remote(RemoteFile, RemotePaste, relay: Bool)

        var name: String {
            switch self {
            case .local(let transfer): transfer.name
            case .remote(let file, _, _): file.name
            }
        }

        var title: String {
            switch self {
            case .remote(_, let paste, _): "\(paste.move ? "Move" : "Copy") “\(name)”"
            case .local(.upload): "Upload “\(name)”"
            case .local(.download): "Download “\(name)”"
            }
        }
    }

    /// One end of an upload or download is a local URL.
    private enum LocalTransfer {
        case upload(URL, to: String)
        case download(RemoteFile, to: URL, refresh: FileBrowser?)

        var name: String {
            switch self {
            case .upload(let url, _): url.lastPathComponent
            case .download(let file, _, _): file.name
            }
        }
    }

    private struct Job {
        var operation: Operation
        let batch: UUID
        var notificationBatch: UUID
        var choice: Choice?
        var confirmedDestination: RemoteFile?
        var needsNewChoice = false
        var partial: PartialTransfer?
        var multipart: S3UploadCheckpoint?
        var downloaded: LocalFileVersion?
    }

    private struct PartialTransfer {
        let stage: TransferStage
        let folder: String
        let source: SourceVersion
        let journal: SFTPStageJournal?
    }

    private enum SourceVersion: Equatable {
        case local(LocalFileVersion)
        case remote(RemoteFile)

        var size: Int64 {
            switch self {
            case .local(let version): version.size
            case .remote(let file): file.size
            }
        }
    }

    private(set) var conflict: Conflict? {
        didSet { browser?.fileConflictChanged(conflict != nil) }
    }
    private(set) var finishing: UUID?
    private weak var browser: FileBrowser?
    @ObservationIgnored private var jobs: [UUID: Job] = [:]
    @ObservationIgnored private var pending: [UUID] = []
    @ObservationIgnored private var batches: [UUID: TransferBatchResult] = [:]
    @ObservationIgnored private var choices: [UUID: Choice] = [:]
    @ObservationIgnored private var active: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var sourceRevision = UUID()
    @ObservationIgnored private var stopped = false

    init(browser: FileBrowser) { self.browser = browser }

    func upload(_ urls: [URL], to path: String) {
        enqueue(urls.map { .local(.upload($0, to: path)) })
    }

    func download(_ files: [RemoteFile], to folder: URL, refresh: FileBrowser? = nil) {
        enqueue(files.map { .local(.download($0, to: folder, refresh: refresh)) })
    }

    func paste(_ request: RemotePaste, relay: Bool) {
        guard let browser, request.revision == browser.sourceRevision, browser.transferClient != nil,
              request.selection.client != nil, relay ? !request.move : request.canCopyDirectly(to: browser) else {
            _ = browser?.addActivity("Paste", state: .failed("Reconnect and copy the selection again."))
            return
        }
        enqueue(request.selection.files.map { .remote($0, request, relay: relay) })
    }

    private func enqueue(_ operations: [Operation]) {
        guard let browser, !stopped else { return }
        let batch = UUID()
        var ids: [UUID] = []
        for operation in operations {
            let id = browser.addActivity(operation.title, state: .queued, isTransfer: true)
            jobs[id] = Job(operation: operation, batch: batch, notificationBatch: batch)
            pending.append(id)
            ids.append(id)
        }
        if !ids.isEmpty { batches[batch] = TransferBatchResult(ids: ids) }
        startNext()
    }

    func canRetry(_ activity: FileBrowser.Activity) -> Bool {
        guard case .failed = activity.state else { return false }
        return jobs[activity.id] != nil
    }

    func canCancel(_ activity: FileBrowser.Activity) -> Bool {
        guard jobs[activity.id] != nil else { return false }
        switch activity.state {
        case .queued, .waitingForChoice, .running: return true
        default: return false
        }
    }

    func retry(_ ids: [UUID]) {
        guard let browser, !stopped else { return }
        let wanted = Set(ids)
        let batch = UUID()
        var retried: [UUID] = []
        for activity in browser.activities where wanted.contains(activity.id) && canRetry(activity) {
            jobs[activity.id]?.notificationBatch = batch
            retried.append(activity.id)
            jobs[activity.id]?.choice = nil
            jobs[activity.id]?.confirmedDestination = nil
            browser.updateActivity(activity.id) { $0.state = .queued }
            pending.append(activity.id)
        }
        if !retried.isEmpty { batches[batch] = TransferBatchResult(ids: retried) }
        startNext()
    }

    func acceptRelay(_ id: UUID) {
        guard let conflict, conflict.id == id, conflict.offerRelay,
              case .remote(let file, let request, false) = jobs[id]?.operation, !request.move else { return }
        jobs[id]?.operation = .remote(file, request, relay: true)
        self.conflict = nil
        browser?.updateActivity(id) { $0.state = .queued }
        pending.insert(id, at: 0)
        startNext()
    }

    func resolve(_ id: UUID, with choice: Choice, forBatch: Bool) {
        guard let conflict, conflict.id == id, !conflict.offerRelay, let job = jobs[id] else { return }
        guard choice != .replace || conflict.canReplace else { return }
        if forBatch { choices[job.batch] = choice }
        jobs[id]?.choice = choice
        jobs[id]?.confirmedDestination = choice == .replace ? conflict.existing : nil
        self.conflict = nil
        browser?.updateActivity(id) { $0.state = .queued }
        pending.insert(id, at: 0)
        startNext()
    }

    func cancel(_ id: UUID) {
        guard finishing != id else { return }
        if active?.id == id {
            active?.task.cancel()
        } else if pending.contains(id) || conflict?.id == id {
            pending.removeAll { $0 == id }
            if conflict?.id == id { conflict = nil }
            finish(id, state: .cancelled)
            startNext()
        }
    }

    func forget(_ id: UUID) {
        guard let job = jobs.removeValue(forKey: id) else { return }
        if let upload = job.multipart, let storage = browser?.client as? S3Client {
            Task { await upload.discard(using: storage) }
        }
        if let partial = job.partial {
            let target = cleanupTarget(for: job.operation, journal: partial.journal)
            Task { await partial.stage.discard(using: target) }
        }
        if !jobs.values.contains(where: { $0.batch == job.batch }) { choices[job.batch] = nil }
    }

    private func cleanupTarget(for operation: Operation, journal: SFTPStageJournal?) -> (any FileSource)? {
        if case .local(.download) = operation { return LocalFiles() }
        guard let client = browser?.transferClient as? SFTPClient, client.stageJournal == journal else { return nil }
        return client
    }

    func stop() {
        stopped = true
        batches.removeAll()
        active?.task.cancel()
        pending.removeAll()
        conflict = nil
        for id in Array(jobs.keys) { forget(id) }
        choices.removeAll()
    }

    /// A VNC session can be reconfigured to browse a different SSH host.
    func sourceChanged() {
        sourceRevision = UUID()
        batches.removeAll()
        pending.removeAll()
        conflict = nil
        active?.task.cancel()
        for id in Array(jobs.keys) { browser?.dismiss(id) }
    }

    func sourceDisconnected() {
        guard !stopped else { return }
        browser?.resetClipboardActions()
        var interrupted = pending
        if let conflict { interrupted.append(conflict.id) }
        pending.removeAll()
        conflict = nil
        for id in interrupted {
            browser?.updateActivity(id) { $0.state = .failed("Connection lost. Reconnect and retry.") }
            recordResult(id, outcome: .failed)
        }
    }

    func sourceReady() {
        startNext()
    }

    private func startNext() {
        guard !stopped, active == nil, conflict == nil, let client = browser?.transferClient else { return }
        guard let id = pending.first, let job = jobs[id] else { return }
        pending.removeFirst()
        browser?.updateActivity(id) { $0.state = .running(progress: nil) }
        let revision = sourceRevision
        active = (id, Task {
            do {
                try await self.run(id, job: job, client: client, revision: revision)
            } catch {
                if revision == self.sourceRevision {
                    let message = (error as? SFTPError)?.description ?? error.localizedDescription
                    if Task.isCancelled { self.finish(id, state: .cancelled) }
                    else {
                        self.browser?.updateActivity(id) { $0.state = .failed(message) }
                        self.recordResult(id, outcome: .failed)
                    }
                }
            }
            if revision == self.sourceRevision, !self.stopped, self.browser?.transferClient == nil {
                self.sourceDisconnected()
            }
            self.finishing = nil
            self.active = nil
            // Failed cleanup is retried on login or when the user submits more work.
            if !self.pending.isEmpty { self.startNext() }
        })
    }

    private func finish(_ id: UUID, state: FileBrowser.Activity.State, result: URL? = nil) {
        switch state {
        case .done: recordResult(id, outcome: .done)
        case .skipped: recordResult(id, outcome: .skipped)
        case .cancelled: recordResult(id, outcome: .cancelled)
        default: break
        }
        forget(id)
        browser?.completeActivity(id, state: state, result: result)
    }

    private func recordResult(_ id: UUID, outcome: TransferBatchResult.Outcome) {
        guard let batch = jobs[id]?.notificationBatch, var result = batches[batch] else { return }
        result.record(id, outcome: outcome)
        guard result.remaining.isEmpty else {
            batches[batch] = result
            return
        }
        batches[batch] = nil
        guard let browser, !browser.isLocal, let connectionID = browser.connectionID else { return }
        TransferNotifications.shared.send(batch: batch, result: result,
                                          connectionID: connectionID, host: browser.notificationHost)
    }

    private func run(_ id: UUID, job: Job, client: any FileSource, revision: UUID) async throws {
        let name = job.operation.name
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else {
            throw SFTPError.failed("Invalid file name.")
        }

        let target: any FileSource
        let folder: String
        let kind: RemoteFile.Kind
        let size: Int64?
        let allowsReplace: Bool
        switch job.operation {
        case .remote(let file, let request, _):
            target = client
            folder = request.folder
            kind = file.kind
            size = file.size
            allowsReplace = false
        case .local(.upload(let url, let destination)):
            allowsReplace = true
            target = client
            folder = destination
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            kind = values.isSymbolicLink == true ? .symlink : values.isDirectory == true ? .directory : .file
            size = values.fileSize.map(Int64.init)
        case .local(.download(let file, let destination, _)):
            allowsReplace = true
            target = LocalFiles()
            folder = destination.path
            kind = file.kind
            size = file.size
        }
        // Copy to Downloads is a download even when both ends are on this Mac.
        // Reject it before creating a staging directory inside the source.
        if case .local(let operation) = job.operation, client.isLocal, target.isLocal, kind == .directory {
            let source = switch operation {
            case .upload(let url, _): url
            case .download(let file, _, _): URL(fileURLWithPath: file.path, isDirectory: true)
            }
            try await LocalFiles.validateCopy(of: source, into: folder)
        }
        let destination = try await target.list(folder)
        try Task.checkCancellation()
        let ignoresCase = target.isLocal && (try? URL(fileURLWithPath: destination.path)
            .resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == false
        func sameName(_ lhs: String, _ rhs: String) -> Bool {
            ignoresCase ? lhs.compare(rhs, options: .caseInsensitive) == .orderedSame : lhs == rhs
        }
        let existing = destination.files.first { sameName($0.name, name) }
        let canReplace = allowsReplace && kind == .file && existing?.kind == .file
        var finalName = name
        var replacing = false
        if let existing {
            let confirmationChanged = job.confirmedDestination.map { $0 != existing } ?? false
            let choice = confirmationChanged ? nil : job.choice ?? (job.needsNewChoice ? nil : choices[job.batch])
            switch choice {
            case .skip:
                finish(id, state: .skipped)
                return
            case .keepBoth:
                finalName = FileBrowser.freeName(name) { candidate in
                    destination.files.contains { sameName($0.name, candidate) }
                }
            case .replace where canReplace:
                finalName = existing.name
                replacing = true
            default:
                if confirmationChanged { jobs[id]?.needsNewChoice = true }
                conflict = Conflict(id: id, name: name, folder: destination.path, canReplace: canReplace, existing: existing)
                browser?.updateActivity(id) { $0.state = .waitingForChoice }
                return
            }
        }
        let finalPath = RemotePath.join(destination.path, finalName)
        let browser = self.browser
        let operation: LocalTransfer
        switch job.operation {
        case .local(let local): operation = local
        case .remote(let file, let request, let relay):
            guard let source = request.selection.client, request.revision == browser?.sourceRevision else {
                throw SFTPError.failed("Source disconnected. Reconnect and copy the selection again.")
            }
            if request.selection.origin === browser, file.kind == .directory,
               destination.path == file.path || destination.path.hasPrefix(RemotePath.join(file.path, "")) {
                throw SFTPError.failed("Choose a destination outside the source folder.")
            }
            let progress = Progress(totalUnitCount: file.size)
            let transfer = RemoteTransfer(source: source, target: client, relay: relay, move: request.move, progress: progress)
            do {
                try await withProgress(id, size: kind == .file ? size : nil, target: target, stage: folder,
                                       name: name, resumedAt: 0, network: progress) {
                    try await transfer.run(file, to: finalPath)
                }
            } catch is S3Client.CopyRejected where !relay && !request.move && request.selection.origin !== browser {
                // A partial folder copy or an ambiguous network error must never
                // trigger a second transfer. Only an explicit refusal gets here.
                try Task.checkCancellation()
                guard revision == sourceRevision, !stopped else { return }
                conflict = Conflict(id: id, name: name, folder: folder, canReplace: false, existing: file, offerRelay: true)
                browser?.updateActivity(id) { $0.state = .waitingForChoice }
                return
            }
            guard revision == sourceRevision else { return }
            finish(id, state: .done)
            if let browser, let path = browser.path, !browser.isLoading,
               path == folder || (request.move && path == RemotePath.parent(of: file.path)) {
                await browser.load(path)
            }
            return
        }
        let s3Progress = client is S3Client ? Progress(totalUnitCount: size ?? 0) : nil
        if target is S3Client, kind == .file, jobs[id]?.multipart == nil {
            jobs[id]?.multipart = S3UploadCheckpoint()
        }
        let checkpoint = jobs[id]?.multipart
        let transfer: (String, Int64, Int64?) async throws -> Void = { stage, offset, sourceSize in
            let stagedFile = RemotePath.join(stage, name)
            let initial = await checkpoint?.completedBytes ?? offset
            s3Progress?.completedUnitCount = initial
            try await self.withProgress(id, size: sourceSize ?? (kind == .file ? size : nil),
                                        target: target, stage: stage, name: name, resumedAt: initial, network: s3Progress) {
                if let storage = client as? S3Client {
                    switch operation {
                    case .upload(let url, _):
                        try await storage.put(url, at: finalPath, replacing: replacing ? existing : nil, progress: s3Progress, checkpoint: checkpoint)
                    case .download(let file, _, _):
                        if let sourceSize {
                            try await storage.downloadParts(storage.object(file.path), size: sourceSize, tag: file.eTag,
                                to: URL(fileURLWithPath: stagedFile), offset: offset, progress: s3Progress, versionID: file.s3VersionID)
                            return
                        }
                        try await storage.fetch(file.path, recursive: file.kind == .directory,
                                                to: URL(fileURLWithPath: stage), as: name, progress: s3Progress)
                    }
                    return
                }
                if sourceSize != nil, let sftp = client as? SFTPClient {
                    switch operation {
                    case .upload(let url, _):
                        try await sftp.uploadWithCheckpoint(url, to: stagedFile, resuming: offset > 0)
                    case .download(let file, _, _):
                        try await sftp.downloadWithCheckpoint(file.path, to: stagedFile, resuming: offset > 0)
                    }
                    return
                }
                switch operation {
                case .upload(let url, _): try await client.upload(url, to: stage)
                case .download(let file, _, _):
                    var recursive = file.kind == .directory
                    if file.kind == .symlink { recursive = await client.isDirectory(file.path) }
                    try await client.download(file.path, recursive: recursive, to: URL(fileURLWithPath: stage), as: name)
                }
            }
        }
        let publish: (String) async throws -> Void = { stage in
            try Task.checkCancellation()
            if replacing {
                let current = try await target.list(destination.path).files.first { sameName($0.name, finalName) }
                guard current == existing else {
                    self.jobs[id]?.needsNewChoice = true
                    throw SFTPError.failed("The destination changed during the transfer. Retry to choose again.")
                }
            }
            try Task.checkCancellation()
            self.finishing = id
            let shouldReplace = replacing
            // Once this starts, finish the rename even if the user closes the view.
            try await Task {
                try await target.finishTransfer(RemotePath.join(stage, name), at: finalPath, replacing: shouldReplace)
            }.value
        }
        if target is S3Client {
            try await transfer(destination.path, 0, nil)
        } else if client is S3Client, case .download(let file, _, _) = operation,
                  file.kind == .file, file.eTag != nil {
            try await downloadS3(id, file: file, folder: destination.path, revision: revision,
                                 transfer: transfer, publish: publish)
        } else if let sftp = client as? SFTPClient, kind == .file {
            try await runResumable(id, operation: operation, client: sftp, target: target,
                                   folder: destination.path, revision: revision, transfer: transfer, publish: publish)
        } else {
            try await target.withTransferStage(in: destination.path) { stage in
                try await transfer(stage, 0, nil)
                try await publish(stage)
            }
        }
        guard revision == sourceRevision else { return }
        finish(id, state: .done, result: target.isLocal ? URL(fileURLWithPath: finalPath) : nil)
        switch operation {
        case .upload: if browser?.path == folder, browser?.isLoading == false { await browser?.load(folder) }
        case .download(_, _, let local):
            let panel = local ?? (browser?.isLocal == true ? browser : nil)
            if panel?.path == destination.path, panel?.isLoading == false { await panel?.load(destination.path) }
        }
    }

    private func sourceVersion(for operation: LocalTransfer, using sftp: SFTPClient) async throws -> SourceVersion {
        switch operation {
        case .upload(let url, _):
            return try await BlockingWork.run {
                guard let version = LocalFileVersion(url) else {
                    throw SFTPError.failed("The source is no longer a regular file.")
                }
                return .local(version)
            }
        case .download(let file, _, _):
            let listing = try await sftp.list(RemotePath.parent(of: file.path))
            guard let current = listing.files.first(where: { $0.path == file.path }), current.kind == .file else {
                throw SFTPError.failed("The source is no longer a regular file.")
            }
            return .remote(current)
        }
    }

    /// Reuse a private staging file only when its identity, timestamps and
    /// size still match the last failed attempt. Each range also pins the ETag.
    private func downloadS3(_ id: UUID, file: RemoteFile, folder: String, revision: UUID,
                            transfer: (String, Int64, Int64?) async throws -> Void,
                            publish: (String) async throws -> Void) async throws {
        let local = LocalFiles()
        var partial = jobs[id]?.partial
        jobs[id]?.partial = nil
        var offset: Int64 = 0
        if let previous = partial {
            let url = URL(fileURLWithPath: RemotePath.join(previous.stage.path, file.name))
            if previous.folder == folder, previous.source == .remote(file),
               let version = jobs[id]?.downloaded, version.size > 0, version.size < file.size,
               LocalFileVersion(url) == version {
                offset = version.size
            } else {
                await previous.stage.discard(using: local)
                partial = nil
            }
        }
        let stage: TransferStage
        if let partial { stage = partial.stage }
        else { stage = try await TransferStage.create(in: folder, on: local) }
        let url = URL(fileURLWithPath: RemotePath.join(stage.path, file.name))
        do {
            try Task.checkCancellation()
            try await transfer(stage.path, offset, file.size)
            guard LocalFileVersion(url)?.size == file.size else {
                throw SFTPError.failed("The downloaded object size does not match the listing.")
            }
            try await publish(stage.path)
            await stage.discard(using: local)
        } catch {
            if !Task.isCancelled, !stopped, revision == sourceRevision, jobs[id] != nil,
               let version = LocalFileVersion(url), version.size > 0, version.size < file.size,
               version.size.isMultiple(of: S3Client.downloadBlockSize) {
                jobs[id]?.partial = PartialTransfer(stage: stage, folder: folder, source: .remote(file), journal: nil)
                jobs[id]?.downloaded = version
            } else {
                await stage.discard(using: local)
            }
            throw error
        }
    }

    private func runResumable(_ id: UUID, operation: LocalTransfer, client: SFTPClient, target: any FileSource,
                              folder: String, revision: UUID, transfer: (String, Int64, Int64?) async throws -> Void,
                              publish: (String) async throws -> Void) async throws {
        var partial = jobs[id]?.partial
        jobs[id]?.partial = nil
        do {
            let source = try await sourceVersion(for: operation, using: client)
            let journal = (target as? SFTPClient)?.stageJournal
            var offset: Int64 = 0
            var expectedDigest: String?
            if let previous = partial {
                // Look up the stage in the destination so a deleted stage is
                // distinguishable from a failed listing during another disconnect.
                let sameDestination = previous.folder == folder && previous.journal == journal
                if sameDestination, previous.source == source,
                   let stagedFolder = try await target.list(folder).files.first(where: { $0.path == previous.stage.path }),
                   stagedFolder.kind == .directory {
                    let listing = try await target.list(previous.stage.path)
                    if listing.path == previous.stage.path {
                        if let file = listing.files.first(where: { $0.name == operation.name }) {
                            if file.kind == .file, file.size >= 0, file.size <= source.size {
                                offset = file.size
                            } else {
                                partial = nil
                            }
                        }
                    } else {
                        partial = nil
                    }
                } else {
                    partial = nil
                }
                if partial == nil {
                    await previous.stage.discard(using: previous.journal == journal ? target : nil)
                }
            }
            if partial == nil {
                let stage = try await TransferStage.create(in: folder, on: target)
                partial = PartialTransfer(stage: stage, folder: folder, source: source, journal: journal)
            }
            guard let current = partial else { return }
            try Task.checkCancellation()
            // An error may arrive after all bytes were written. Start over
            // in that case: reput requires a strictly shorter destination.
            if offset >= source.size { offset = 0 }
            if offset > 0 {
                switch operation {
                case .upload(let url, _):
                    let staged = RemotePath.join(current.stage.path, operation.name)
                    if try await !client.uploadPrefixMatches(url, staged: staged, length: offset) {
                        offset = 0
                    }
                case .download(let file, _, _):
                    expectedDigest = try await client.remoteContentDigest(file.path)
                    if expectedDigest == nil { offset = 0 }
                }
            }
            try Task.checkCancellation()
            try await transfer(current.stage.path, offset, source.size)
            let finished = try await target.list(current.stage.path)
            let stagedFile = finished.files.first { $0.name == operation.name }
            guard try await sourceVersion(for: operation, using: client) == source,
                  finished.path == current.stage.path, stagedFile?.kind == .file, stagedFile?.size == source.size else {
                partial = nil
                await current.stage.discard(using: target)
                throw SFTPError.failed("The source changed or the transferred size did not match. Retry to start over.")
            }
            if let expectedDigest {
                let url = URL(fileURLWithPath: RemotePath.join(current.stage.path, operation.name))
                let digest = try await SFTPClient.contentDigest(of: url)
                let actual = digest.map { String(format: "%02x", $0) }.joined()
                if actual != expectedDigest {
                    partial = nil
                    await current.stage.discard(using: target)
                    throw SFTPError.failed("The continued download failed its checksum. Retry to download it from the start.")
                }
            }
            try await publish(current.stage.path)
            await current.stage.discard(using: target)
        } catch {
            if let partial {
                if Task.isCancelled || stopped || revision != sourceRevision || jobs[id] == nil {
                    await partial.stage.discard(using: target)
                } else {
                    jobs[id]?.partial = partial
                }
            }
            throw error
        }
    }

    private func withProgress(_ id: UUID, size: Int64?, target: any FileSource, stage: String, name: String,
                              resumedAt offset: Int64, network: Progress? = nil, work: () async throws -> Void) async throws {
        guard let size, size > 0 else { try await work(); return }
        let browser = self.browser
        let monitor = Task {
            let clock = ContinuousClock()
            var previousSample = (bytes: offset, time: clock.now)
            var rate: Double?
            while !Task.isCancelled {
                let bytes: Int64
                if let network {
                    bytes = network.completedUnitCount
                } else if target.isLocal {
                    let file = RemotePath.join(stage, name)
                    bytes = (try? FileManager.default.attributesOfItem(atPath: file)[.size] as? Int64) ?? 0
                } else {
                    bytes = (try? await target.list(stage).files.first { $0.name == name }?.size) ?? 0
                }
                guard !Task.isCancelled else { break }
                let now = clock.now
                let elapsed = previousSample.time.duration(to: now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                if bytes > previousSample.bytes, seconds >= 0.9 {
                    let currentRate = Double(bytes - previousSample.bytes) / seconds
                    rate = rate.map { $0 * 0.65 + currentRate * 0.35 } ?? currentRate
                    previousSample = (bytes, now)
                } else if bytes < previousSample.bytes || seconds >= 3 {
                    rate = nil
                    previousSample = (bytes, now)
                }
                let progress = min(1, Double(bytes) / Double(size))
                let eta = rate.flatMap { bytes < size && $0 > 0 ? ceil(Double(size - bytes) / $0) : nil }
                browser?.updateActivity(id) {
                    $0.state = .running(progress: progress)
                    $0.transferRate = rate
                    $0.transferETA = eta
                }
                try? await Task.sleep(for: target.isLocal ? .milliseconds(250) : .seconds(1))
            }
        }
        defer { monitor.cancel() }
        try await work()
    }

}
