import Foundation

extension S3Client {
    struct CopyRejected: LocalizedError {
        let status: Int
        var errorDescription: String? { "The server rejected the S3 copy (HTTP \(status))." }
    }

    struct CopyItem {
        let source: Object
        let destination: Object
        let tag: String
        let size: Int64
        var versionID: String? = nil
    }

    /// S3 has no atomic rename. Capture exact keys, including empty markers,
    /// copy and verify the whole selection before conditionally deleting any.
    func copy(_ file: RemoteFile, to path: String, move: Bool, progress: Progress? = nil,
              from origin: S3Client? = nil) async throws {
        let reader = origin ?? self
        guard canCopyDirectly(from: reader), !move || transport === reader.transport else {
            throw SFTPError.failed("Copy the selection again using the original connection.")
        }
        let destination = try object(path)
        let source = try reader.object(file.path)
        let directory = file.kind == .directory
        let root = directory ? try reader.resolve(file.path) : source
        guard !path.hasSuffix("/"), root != destination,
              !(directory && root.bucket == destination.bucket && destination.key.hasPrefix(root.key + "/")) else {
            throw SFTPError.failed("Choose a different destination outside the source folder.")
        }
        let parent = RemotePath.parent(of: path)
        let existing = try await list(parent).files
        guard !existing.contains(where: { $0.name == RemotePath.name(of: path) }) else {
            throw SFTPError.failed("An item already exists at the destination. Choose another name.")
        }

        var items: [CopyItem] = []
        if directory {
            let prefixLength = root.key.utf8.count + 1
            for entry in try await reader.contents(of: root) {
                let suffix = String(decoding: entry.target.key.utf8.dropFirst(prefixLength), as: UTF8.self)
                items.append(CopyItem(source: entry.target,
                                      destination: Object(bucket: destination.bucket, key: destination.key + "/" + suffix),
                                      tag: entry.tag, size: entry.size))
            }
        } else if let tag = file.eTag {
            items.append(CopyItem(source: source, destination: destination, tag: tag, size: file.size))
        }
        guard !items.isEmpty else { throw SFTPError.failed("Cannot verify the source. Refresh and retry.") }
        var copied: [(CopyItem, String)] = []
        do {
            for item in items {
                guard !item.tag.isEmpty, item.tag != "*" else { throw SFTPError.failed("Missing source ETag.") }
                let tag = try await copyObject(item, progress: directory ? nil : progress)
                copied.append((item, tag))
            }
            guard move else { return }
            for (item, tag) in copied {
                let (_, head) = try await send("HEAD", item.destination, headers: ["if-match": tag])
                guard head.value(forHTTPHeaderField: "ETag") == tag,
                      head.value(forHTTPHeaderField: "Content-Length") == String(item.size) else {
                    throw SFTPError.failed("Unable to verify the copy.")
                }
            }
        } catch {
            if copied.isEmpty { throw error }
            throw SFTPError.failed("Copy incomplete. Some copies may remain. No originals were deleted. \(Self.reason(error))")
        }
        for (item, _) in copied.reversed() {
            do {
                try await removeUnchanged(StoredObject(target: item.source, tag: item.tag, size: item.size))
            } catch {
                throw SFTPError.failed("Copied, but some originals may remain. \(Self.reason(error))")
            }
        }
    }

    private static func reason(_ error: any Error) -> String {
        (error as? SFTPError)?.description ?? error.localizedDescription
    }

    func copyObject(_ item: CopyItem, progress: Progress?, condition: [String: String] = ["if-none-match": "*"]) async throws -> String {
        let head = try await verifiedHeaders(StoredObject(target: item.source, tag: item.tag, size: item.size),
                                             versionID: item.versionID)
        var headers = ["x-amz-copy-source": S3Signer.copySource(bucket: item.source.bucket, key: item.source.key,
                                                               versionID: item.versionID),
                       "x-amz-copy-source-if-match": item.tag]
        let failure = SFTPError.failed("The server did not confirm the copy.")
        if item.size <= 5_000_000_000 {
            // CopyObject copies user metadata by default, but resets the storage class.
            headers["x-amz-storage-class"] = head.value(forHTTPHeaderField: "x-amz-storage-class")
            headers.merge(condition) { _, value in value }
            let (body, _) = try await send("PUT", item.destination, headers: headers)
            let result = try Self.xml(body)
            guard result.name == "CopyObjectResult", let tag = result.childValue("ETag"), !tag.isEmpty else { throw failure }
            return tag
        }

        let metadata = try Self.metadataForRewrite(head, editing: false)
        let id = try await initiate(item.destination, metadata: metadata)
        do {
            var tags: [String] = []
            let chunk = max(Int64(128 * 1024 * 1024), try Self.partSize(item.size))
            for start in stride(from: Int64(0), to: item.size, by: Int(chunk)) {
                let end = min(start + chunk, item.size) - 1
                headers["x-amz-copy-source-range"] = "bytes=\(start)-\(end)"
                let (body, _) = try await send("PUT", item.destination,
                    query: ["uploadId": id, "partNumber": String(tags.count + 1)], headers: headers)
                let part = try Self.xml(body)
                guard part.name == "CopyPartResult", let tag = part.childValue("ETag"), !tag.isEmpty else { throw failure }
                tags.append(tag)
                progress?.completedUnitCount = end + 1
            }
            return try await complete(item.destination, id: id, tags: tags, condition: condition)
        } catch {
            await abort(item.destination, id: id)
            throw error
        }
    }
}
