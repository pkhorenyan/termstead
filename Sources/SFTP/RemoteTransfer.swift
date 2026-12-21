import Foundation

/// One queued top-level item. No source deletion is allowed on a relay.
struct RemoteTransfer: Sendable {
    let source: any FileSource
    let target: any FileSource
    let relay: Bool
    let move: Bool
    let progress: Progress

    func run(_ file: RemoteFile, to path: String) async throws {
        guard !source.isLocal, !target.isLocal, !(move && relay) else { throw SFTPError.notReady }
        try await validate(file)
        if !relay {
            if let storage = target as? S3Client {
                guard let reader = source as? S3Client else { throw SFTPError.notReady }
                try await storage.copy(file, to: path, move: move, progress: progress, from: reader)
                return
            }
            guard path != file.path, !path.hasPrefix(file.path + "/") else {
                throw SFTPError.failed("Choose a destination outside the source folder.")
            }
            if move {
                try await target.rename(file.path, to: path)
                return
            }
        }

        // Snapshot names before creating anything. Two different connections
        // can still point at the same storage, including through aliases.
        let entries = try await plan(file)
        try Task.checkCancellation()
        if target is SFTPClient {
            try await target.withTransferStage(in: RemotePath.parent(of: path)) { folder in
                let staged = RemotePath.join(folder, RemotePath.name(of: path))
                try await transfer(entries, to: staged)
                try Task.checkCancellation()
                try await target.finishTransfer(staged, at: path, replacing: false)
            }
        } else {
            do {
                try await transfer(entries, to: path)
            } catch {
                if file.kind == .directory {
                    throw SFTPError.failed("Folder copy incomplete. Completed objects may remain on S3. Originals are unchanged.")
                }
                throw error
            }
        }
    }

    private func validate(_ file: RemoteFile) async throws {
        try Task.checkCancellation()
        let parent = file.kind == .file && file.path.hasSuffix("/") ?
            String(file.path.dropLast()) : RemotePath.parent(of: file.path)
        let listing = try await source.list(parent)
        guard listing.files.contains(where: {
            $0.path.utf8.elementsEqual(file.path.utf8) && $0.kind == file.kind && $0.size == file.size &&
                $0.modified == file.modified && $0.eTag == file.eTag
        }) else { throw SFTPError.failed("Source changed. Refresh and copy the selection again.") }
    }

    private struct Entry {
        let file: RemoteFile
        let suffix: String
    }

    private func plan(_ root: RemoteFile) async throws -> [Entry] {
        var pending = [Entry(file: root, suffix: "")]
        var entries = [Entry]()
        var names = Set<String>()
        while let entry = pending.popLast() {
            try Task.checkCancellation()
            let file = entry.file
            guard S3Client.validComponent(file.name), !file.name.contains(where: \.isNewline),
                  file.kind != .symlink, file.size >= 0, names.insert(entry.suffix).inserted else {
                throw SFTPError.failed("Cannot copy links, duplicate names or unsupported paths.")
            }
            entries.append(entry)
            if file.kind == .directory {
                let listing: (path: String, files: [RemoteFile])
                if let storage = source as? S3Client {
                    listing = try await storage.list(file.path, requireFolder: true)
                } else {
                    listing = try await source.list(file.path)
                }
                if source is SFTPClient, !listing.path.utf8.elementsEqual(file.path.utf8) {
                    throw SFTPError.failed("Source folder changed.")
                }
                for child in listing.files.reversed() {
                    pending.append(Entry(file: child, suffix: entry.suffix + "/" + child.name))
                }
            }
        }
        return entries
    }

    private func transfer(_ entries: [Entry], to root: String) async throws {
        var reader: SFTPStream?
        var writer: SFTPStream?
        if let sftp = source as? SFTPClient { reader = try await SFTPStream.connect(sftp) }
        if relay, let sftp = target as? SFTPClient { writer = try await SFTPStream.connect(sftp) }
        for entry in entries {
            try Task.checkCancellation()
            let path = root + entry.suffix
            let file = entry.file
            if file.kind == .directory {
                try await target.makeDirectory(path)
                continue
            }
            let stamp = try await reader?.checkRegular(file.path, size: file.size)
            if !relay, let reader {
                try await reader.copy(file, to: path, progress: progress)
            } else {
                let handle = try await reader?.open(file.path, writing: false)
                let input = Input(file: file, storage: source as? S3Client, reader: reader,
                                  handle: handle, stamp: stamp)
                if let writer {
                    let output = try await writer.open(path, writing: true)
                    var offset: Int64 = 0
                    while offset < file.size {
                        let count = min(input.storage == nil ? 1024 * 1024 : S3Client.downloadBlockSize, file.size - offset)
                        let data = try await input.read(offset, count: count)
                        try await writer.write(data, to: output, at: offset)
                        offset += count
                        progress.completedUnitCount = offset
                    }
                    if file.size == 0 { _ = try await input.read(0, count: 0) }
                    try await writer.close(output)
                } else if let storage = target as? S3Client {
                    try await put(input, into: storage, at: path)
                } else { throw SFTPError.notReady }
                if let handle { try await reader?.close(handle) }
            }
            if let output = writer ?? (relay ? nil : reader) {
                _ = try await output.checkRegular(path, size: file.size)
                if let reader, try await reader.checkRegular(file.path, size: file.size) != stamp {
                    throw SFTPError.failed("The source changed during the copy.")
                }
            }
        }
    }

    private struct Input {
        let file: RemoteFile
        let storage: S3Client?
        let reader: SFTPStream?
        let handle: Data?
        let stamp: UInt32?

        func verifySource() async throws {
            if let reader, try await reader.checkRegular(file.path, size: file.size) != stamp {
                throw SFTPError.failed("The source changed during the copy.")
            }
        }

        func read(_ offset: Int64, count: Int64) async throws -> Data {
            try Task.checkCancellation()
            if let reader, let handle { return try await reader.read(handle, at: offset, count: Int(count)) }
            guard let storage, let tag = file.eTag, !tag.isEmpty, tag != "*" else {
                throw SFTPError.failed("Missing source ETag.")
            }
            let object = try storage.object(file.path)
            var data = Data()
            repeat {
                let length = min(S3Client.downloadBlockSize, count - Int64(data.count))
                let (block, _) = try await storage.readBlock(object, size: file.size, tag: tag,
                    position: offset + Int64(data.count), count: length)
                data.append(block)
            } while data.count < count
            return data
        }
    }

    private func put(_ input: Input, into storage: S3Client, at path: String) async throws {
        let object = try storage.object(path)
        let condition = ["if-none-match": "*"]
        let size = input.file.size
        let chunk = try S3Client.partSize(size)
        guard chunk <= 64 * 1024 * 1024 else { throw SFTPError.failed("Object too large for a bounded S3 relay.") }
        var metadata: [String: String] = [:]
        if let source = input.storage {
            let head = try await source.verifiedHeaders(source.storedObject(input.file))
            metadata = try S3Client.metadataForRewrite(head, editing: false)
        }
        if size <= chunk {
            let data = try await input.read(0, count: size)
            try await input.verifySource()
            let headers = metadata.merging(condition) { _, required in required }
            try await storage.send("PUT", object, headers: headers, body: data, progress: progress)
            return
        }
        let upload = try await storage.initiate(object, metadata: metadata)
        do {
            var tags = [String]()
            var offset: Int64 = 0
            while offset < size {
                let length = min(size - offset, chunk)
                let data = try await input.read(offset, count: length)
                let (_, response) = try await storage.send("PUT", object,
                    query: ["uploadId": upload, "partNumber": String(tags.count + 1)],
                    body: data, progress: progress, offset: offset)
                guard let tag = response.value(forHTTPHeaderField: "ETag"), !tag.isEmpty else {
                    throw SFTPError.failed("No ETag for the uploaded part.")
                }
                tags.append(tag)
                offset += length
            }
            try await input.verifySource()
            _ = try await storage.complete(object, id: upload, tags: tags, condition: condition)
        } catch {
            await storage.abort(object, id: upload)
            throw error
        }
    }
}
