import Foundation
import CryptoKit
import UniformTypeIdentifiers

extension S3Client {
    /// HEAD also protects against stale edits on services that ignore conditional
    /// writes. The PUT itself still requires If-Match to cover concurrent writers.
    func replaceEditedObject(_ file: RemoteFile, with snapshot: URL) async throws -> String? {
        guard let tag = file.eTag, !tag.isEmpty else {
            throw SFTPError.failed("No ETag for the opened object. Your changes are saved locally.")
        }
        let (_, current) = try await send("HEAD", object(file.path))
        guard current.value(forHTTPHeaderField: "ETag") == tag else {
            throw SFTPError.failed("The S3 object changed after opening. Your changes are saved locally.")
        }
        let metadata = try Self.metadataForRewrite(current, editing: true)
        return try await put(snapshot, at: file.path, replacing: file, progress: nil, metadata: metadata)
    }

    static func metadataForRewrite(_ current: HTTPURLResponse, editing: Bool) throws -> [String: String] {
        var metadata: [String: String] = [:]
        let preserved = ["content-type", "content-disposition", "content-language", "cache-control", "expires",
                         "x-amz-storage-class", "x-amz-website-redirect-location"]
        for (field, value) in current.allHeaderFields {
            guard let name = (field as? String)?.lowercased(), let value = value as? String,
                  preserved.contains(name) || name.hasPrefix("x-amz-meta-") else { continue }
            metadata[name] = value
        }
        if !editing { metadata["content-encoding"] = current.value(forHTTPHeaderField: "Content-Encoding") }
        guard !editing || current.value(forHTTPHeaderField: "Content-Encoding") == nil,
              (current.value(forHTTPHeaderField: "x-amz-tagging-count") ?? "0") == "0" else {
            throw SFTPError.failed(editing ? "Encoded or tagged objects cannot be edited in place. Your changes are saved locally." : "This copy cannot preserve object tags.")
        }
        if let encryption = current.value(forHTTPHeaderField: "x-amz-server-side-encryption") {
            guard encryption == "AES256" else {
                throw SFTPError.failed(editing ? "This object's encryption settings require a separate upload. Your changes are saved locally." : "This copy cannot preserve the object's encryption settings.")
            }
            metadata["x-amz-server-side-encryption"] = encryption
        }
        return metadata
    }

    func upload(_ local: URL, to remoteDirectory: String) async throws {
        try await put(local, at: RemotePath.join(remoteDirectory, local.lastPathComponent), replacing: nil, progress: nil)
    }

    /// The PUT or multipart completion publishes the final key directly. The
    /// SFTP temporary directory + rename sequence would require copy/delete.
    @discardableResult
    func put(_ local: URL, at path: String, replacing existing: RemoteFile?, progress: Progress?,
             metadata: [String: String] = [:], checkpoint: S3UploadCheckpoint? = nil) async throws -> String? {
        try Task.checkCancellation()
        let target = try object(path)
        let values = try local.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard values.isSymbolicLink != true else { throw SFTPError.failed("S3 uploads cannot follow symbolic links.") }
        if values.isDirectory == true {
            try await makeDirectory(path)
            for child in try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil) {
                try await upload(child, to: path)
            }
            return nil
        }
        guard values.isRegularFile == true, let version = LocalFileVersion(local) else {
            throw SFTPError.failed("Choose a regular file or folder.")
        }
        let condition: [String: String]
        if let existing {
            guard let tag = existing.eTag, tag.hasPrefix("\""), tag.hasSuffix("\""),
                  tag.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw SFTPError.failed("Missing object ETag. Choose Keep Both to upload safely.")
            }
            condition = ["if-match": tag]
        } else {
            condition = ["if-none-match": "*"]
        }
        var objectHeaders = metadata
        if objectHeaders["content-type"] == nil {
            let ext = (target.key as NSString).pathExtension
            objectHeaders["content-type"] = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
        let chunk = try Self.partSize(version.size)
        let changed = SFTPError.failed("The source changed during upload. Please retry.")
        if version.size <= chunk {
            if let checkpoint { await checkpoint.discard(using: self) }
            let stream = try FileHandle(forReadingFrom: local)
            defer { try? stream.close() }
            let data = try stream.read(upToCount: Int(chunk)) ?? Data()
            guard data.count == version.size, LocalFileVersion(local) == version else { throw changed }
            let headers = objectHeaders.merging(condition) { _, required in required }
            let (_, result) = try await send("PUT", target, headers: headers, body: data, progress: progress)
            return result.value(forHTTPHeaderField: "ETag")
        }
        let state = checkpoint ?? S3UploadCheckpoint()
        do {
            return try await state.upload(using: self, url: local, version: version, target: target,
                                          chunk: chunk, metadata: objectHeaders, condition: condition, progress: progress)
        } catch {
            if checkpoint == nil || Task.isCancelled { await state.discard(using: self) }
            throw error
        }
    }

    static func partSize(_ size: Int64) throws -> Int64 {
        let mib: Int64 = 1024 * 1024
        guard size >= 0, size <= 10_000 * 5120 * mib else {
            throw SFTPError.failed("File exceeds the multipart upload limit.")
        }
        return max(16, (size + 10_000 * mib - 1) / (10_000 * mib)) * mib
    }

    func initiate(_ target: Object, metadata: [String: String]) async throws -> String {
        let (created, _) = try await send("POST", target, query: ["uploads": ""], headers: metadata)
        guard let id = try Self.xml(created).childValue("UploadId"), !id.isEmpty else {
            throw SFTPError.failed("The storage server did not start a multipart upload.")
        }
        return id
    }

    func abort(_ target: Object, id: String) async {
        await Task { _ = try? await send("DELETE", target, query: ["uploadId": id]) }.value
    }

    func complete(_ target: Object, id: String, tags: [String], condition: [String: String]) async throws -> String {
        let manifest = XMLElement(name: "CompleteMultipartUpload")
        for (index, tag) in tags.enumerated() {
            let item = XMLElement(name: "Part")
            item.addChild(XMLElement(name: "PartNumber", stringValue: String(index + 1)))
            item.addChild(XMLElement(name: "ETag", stringValue: tag))
            manifest.addChild(item)
        }
        var headers = condition
        headers["content-type"] = "application/xml"
        let (response, _) = try await send("POST", target, query: ["uploadId": id], headers: headers,
                                           body: Data(manifest.xmlString.utf8))
        // Completion can return an Error document with HTTP 200.
        let result = try Self.xml(response)
        guard result.name == "CompleteMultipartUploadResult", let tag = result.childValue("ETag"), !tag.isEmpty else {
            throw SFTPError.failed("The server did not complete the multipart upload.")
        }
        return tag
    }
}

/// One checkpoint per queued file. Only acknowledged parts count. A failed
/// part can safely be re-sent with the same upload ID and part number.
actor S3UploadCheckpoint {
    private struct Pending {
        let target: S3Client.Object
        let version: LocalFileVersion
        let condition: [String: String]
        let id: String
        var tags: [String] = []
    }
    private var pending: Pending?
    private var completedParts: Int { pending?.tags.count ?? 0 }
    var completedBytes: Int64 {
        guard let size = pending?.version.size, let chunk = try? S3Client.partSize(size) else { return 0 }
        return min(size, Int64(completedParts) * chunk)
    }

    func discard(using client: S3Client) async {
        guard let current = pending else { return }
        pending = nil
        await client.abort(current.target, id: current.id)
    }

    func upload(using client: S3Client, url: URL, version: LocalFileVersion, target: S3Client.Object,
                chunk: Int64, metadata: [String: String], condition: [String: String], progress: Progress?) async throws -> String {
        if let old = pending {
            if old.target != target || old.version != version || old.condition != condition {
                await discard(using: client)
            } else {
                // A server lifecycle rule may have cleaned up the upload.
                do {
                    try await client.send("GET", target, query: ["uploadId": old.id, "max-parts": "1"])
                } catch SFTPError.failed(let message) where message.hasPrefix("S3 404") {
                    pending = nil
                } catch SFTPError.failed(let message) where message.hasPrefix("S3 403") {
                    // ListParts is optional. We still have the acknowledged ETags.
                }
            }
        }
        if pending == nil {
            let id = try await client.initiate(target, metadata: metadata)
            pending = Pending(target: target, version: version, condition: condition, id: id)
        }
        guard let state = pending else { throw CancellationError() }
        var offset = min(Int64(state.tags.count) * chunk, version.size)
        progress?.completedUnitCount = offset
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        try stream.seek(toOffset: UInt64(offset))
        let changed = SFTPError.failed("The source changed during upload. Please retry.")
        while offset < version.size {
            try Task.checkCancellation()
            let length = Int(min(chunk, version.size - offset))
            // Hash in small blocks even when a multi-terabyte source needs
            // GiB-sized parts. libcurl reads exactly this slice from disk.
            var hash = SHA256()
            var remaining = length
            while remaining > 0 {
                try Task.checkCancellation()
                guard let block = try stream.read(upToCount: min(remaining, 1024 * 1024)), !block.isEmpty else { throw changed }
                hash.update(data: block)
                remaining -= block.count
            }
            guard LocalFileVersion(url) == version else { throw changed }
            let slice = S3Transport.Slice(url: url, offset: offset, length: length, digest: hash.finalize().s3Hex)
            let (_, response) = try await client.send("PUT", target,
                query: ["uploadId": state.id, "partNumber": String(completedParts + 1)],
                progress: progress, offset: offset, slice: slice)
            guard let tag = response.value(forHTTPHeaderField: "ETag"), !tag.isEmpty else {
                throw SFTPError.failed("The server did not confirm the uploaded part.")
            }
            guard pending?.id == state.id else { throw CancellationError() }
            pending?.tags.append(tag)
            offset += Int64(length)
        }
        guard LocalFileVersion(url) == version else { throw changed }
        guard let current = pending else { throw CancellationError() }
        let result = try await client.complete(target, id: current.id, tags: current.tags, condition: condition)
        pending = nil
        return result
    }
}
