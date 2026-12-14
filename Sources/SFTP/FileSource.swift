import AppKit
import CryptoKit
import Darwin

/// Where the Files panel's files are: a server over SFTP, or this Mac for a
/// local terminal. Paths are absolute, `/` between folders, either way.
protocol FileSource: Sendable {
    /// This Mac's own disk: deleting moves to the Trash, and a file opens
    /// where it is instead of as a copy sent back on save.
    var isLocal: Bool { get }
    func home() async throws -> String
    /// Lists `path` and returns it resolved — through symlinks — with its entries.
    func list(_ path: String) async throws -> (path: String, files: [RemoteFile])
    /// Whether `path` is a directory, following symlinks.
    func isDirectory(_ path: String) async -> Bool
    func download(_ remote: String, recursive: Bool, to localDirectory: URL, as name: String) async throws
    func upload(_ local: URL, to remoteDirectory: String) async throws
    /// Writes a local file over a remote one, for Open and Edit.
    func replace(_ remote: String, with local: URL, matching expectedContents: SHA256Digest?) async throws
    func makeDirectory(_ path: String) async throws
    func rename(_ path: String, to newPath: String) async throws
    func removeFile(_ path: String) async throws
    func removeDirectory(_ path: String) async throws
    func makeTransferStage(_ path: String) async throws
    func discardTransferStage(_ path: String) async throws
    func finishTransfer(_ path: String, at destination: String, replacing: Bool) async throws
    /// The folder the tab's shell is in, for "follow the terminal".
    func terminalDirectory() async -> String?
}

extension FileSource {
    func replace(_ remote: String, with local: URL) async throws {
        try await replace(remote, with: local, matching: nil)
    }

    func makeTransferStage(_ path: String) async throws { try await makeDirectory(path) }
    func discardTransferStage(_ path: String) async throws { try await removeDirectory(path) }
    func finishTransfer(_ path: String, at destination: String, replacing: Bool) async throws {
        try await rename(path, to: destination)
    }

    func withTransferStage(in folder: String, isolation: isolated (any Actor)? = #isolation,
                           _ work: (String) async throws -> Void) async throws {
        let stage = try await TransferStage.create(in: folder, on: self)
        do {
            try await work(stage.path)
        } catch {
            await stage.discard(using: self)
            throw error
        }
        await stage.discard(using: self)
    }
}

/// Holds the journal lock while a remote stage belongs to a live transfer.
struct TransferStage: Sendable {
    let path: String
    private let record: SFTPStageJournal.Record?

    static func create(in folder: String, on target: any FileSource) async throws -> Self {
        let path = RemotePath.join(folder, SFTPStageJournal.prefix + UUID().uuidString.lowercased())
        let record: SFTPStageJournal.Record?
        if let journal = (target as? SFTPClient)?.stageJournal {
            record = try await BlockingWork.run { try journal.register(path) }
        } else {
            record = nil
        }
        let stage = Self(path: path, record: record)
        do {
            try Task.checkCancellation()
            try await target.makeTransferStage(path)
            return stage
        } catch {
            await stage.discard(using: target)
            throw error
        }
    }

    func discard(using target: (any FileSource)?) async {
        defer { record?.close() }
        guard let target else { return }
        let cleanupSource: any FileSource = (target as? SFTPClient)?.requiringMaster() ?? target
        // Cleanup must still run after cancellation.
        let removed = await Task { (try? await cleanupSource.discardTransferStage(path)) != nil }.value
        if removed { record?.remove() }
    }
}

extension SFTPClient: FileSource {
    var isLocal: Bool { false }
}

/// Read fresh metadata rather than URL's cached values. An editor can
/// restore mtime after writing in place, so include the status change time.
struct LocalFileVersion: Equatable, Sendable {
    private struct Timestamp: Equatable, Sendable {
        let seconds: time_t
        let nanos: Int

        init(_ value: timespec) {
            seconds = value.tv_sec
            nanos = value.tv_nsec
        }
    }

    private let device: dev_t
    private let created, modified, changed: Timestamp
    let inode: ino_t
    let size: off_t

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        created = Timestamp(info.st_birthtimespec)
        modified = Timestamp(info.st_mtimespec)
        changed = Timestamp(info.st_ctimespec)
    }
}

/// This Mac's disk, optionally following the folder of a local terminal.
struct LocalFiles: FileSource {
    /// The tab's shell, and its terminal, for "follow the terminal".
    var shellPID: pid_t = -1
    var terminalFD: Int32 = -1

    var isLocal: Bool { true }

    func home() async throws -> String {
        FileManager.default.homeDirectoryForCurrentUser.path
    }

    func list(_ path: String) async throws -> (path: String, files: [RemoteFile]) {
        try await Self.offMain {
            // realpath, as the kernel names the shell's folder: URL's own
            // resolving drops `/private` from `/private/var`, and following
            // the terminal would see a move on every Return.
            let resolved = URL(fileURLWithPath: Self.realPath(path) ?? path)
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey,
                                          .contentModificationDateKey]
            let urls: [URL]
            do {
                urls = try FileManager.default.contentsOfDirectory(at: resolved, includingPropertiesForKeys: keys)
            } catch {
                throw SFTPError.failed(Self.message(error, path: resolved.path))
            }
            let files = urls.map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
                let kind: RemoteFile.Kind = values?.isSymbolicLink == true ? .symlink
                    : values?.isDirectory == true ? .directory : .file
                let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value
                return RemoteFile(name: url.lastPathComponent,
                                  path: RemotePath.join(resolved.path, url.lastPathComponent),
                                  kind: kind, size: Int64(values?.fileSize ?? 0),
                                  modified: values?.contentModificationDate,
                                  permissions: mode.map(Self.permissions) ?? "",
                                  owner: attributes[.ownerAccountName] as? String ?? "",
                                  group: attributes[.groupOwnerAccountName] as? String ?? "",
                                  hasHiddenFlag: values?.isHidden == true)
            }
            return (resolved.path, files)
        }
    }

    func isDirectory(_ path: String) async -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    func download(_ remote: String, recursive: Bool, to localDirectory: URL, as name: String) async throws {
        try await copy(URL(fileURLWithPath: remote), to: localDirectory.appendingPathComponent(name))
    }

    func upload(_ local: URL, to remoteDirectory: String) async throws {
        try await copy(local, to: URL(fileURLWithPath: remoteDirectory).appendingPathComponent(local.lastPathComponent))
    }

    func replace(_ remote: String, with local: URL, matching expectedContents: SHA256Digest?) async throws {
        // Never called: a local file is edited where it is.
        try await Self.offMain {
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: remote), withItemAt: local)
        }
    }

    func makeDirectory(_ path: String) async throws {
        try await Self.offMain {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        }
    }

    func rename(_ path: String, to newPath: String) async throws {
        try await Self.offMain { try FileManager.default.moveItem(atPath: path, toPath: newPath) }
    }

    /// To the Trash, as Finder does: on this Mac a delete can be taken back.
    func removeFile(_ path: String) async throws {
        try await Self.offMain { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) }
    }

    func removeDirectory(_ path: String) async throws {
        try await removeFile(path)
    }

    func makeTransferStage(_ path: String) async throws {
        try await Self.offMain {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
    }

    func discardTransferStage(_ path: String) async throws {
        try await Self.offMain { try FileManager.default.removeItem(atPath: path) }
    }

    func finishTransfer(_ path: String, at destination: String, replacing: Bool) async throws {
        try await Self.offMain {
            guard renamex_np(path, destination, replacing ? 0 : UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    /// The working folder of what runs in the terminal — the shell, or a
    /// shell started from it (`bash`, `sudo -s` aside: another user's process
    /// tells nothing). macOS says it directly; no prompt has to be read.
    func terminalDirectory() async -> String? {
        guard shellPID > 0 else { return nil }
        let foreground = terminalFD >= 0 ? tcgetpgrp(terminalFD) : -1
        return Self.workingDirectory(of: foreground > 0 ? foreground : shellPID)
            ?? Self.workingDirectory(of: shellPID)
    }

    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.hasPrefix("/") ? path : nil
    }

    static func validateCopy(of directory: URL, into folder: String) async throws {
        try await offMain {
            let destination = URL(fileURLWithPath: folder, isDirectory: true)
            var relationship: FileManager.URLRelationship = .other
            try FileManager.default.getRelationship(&relationship,
                ofDirectoryAt: directory.resolvingSymlinksInPath(), toItemAt: destination.resolvingSymlinksInPath())
            guard relationship == .other else {
                throw SFTPError.failed("A folder cannot be copied into itself.")
            }
        }
    }

    private func copy(_ source: URL, to target: URL) async throws {
        try await Self.offMain {
            do {
                try FileManager.default.copyItem(at: source, to: target)
            } catch {
                throw SFTPError.failed(Self.message(error, path: source.path))
            }
        }
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// `rwxr-xr-x`, as `ls` writes it.
    static func permissions(_ mode: UInt16) -> String {
        // Keep s/S and t/T when Properties converts the display back to octal.
        var buffer = [CChar](repeating: 0, count: 12)
        strmode(Int32(mode), &buffer)
        return String(decoding: buffer[1...9].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func message(_ error: any Error, path: String) -> String {
        let reason = (error as NSError).localizedFailureReason ?? error.localizedDescription
        return "\(RemotePath.name(of: path)): \(reason)"
    }

    /// A big folder or a big copy must not hold up the main thread, nor a
    /// thread of Swift's shared pool (`BlockingWork`).
    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await BlockingWork.run(work)
    }
}
