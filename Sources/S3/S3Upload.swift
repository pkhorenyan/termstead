import Foundation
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
        var metadata: [String: String] = [:]
        let preserved = ["content-type", "content-disposition", "content-language", "cache-control", "expires",
                         "x-amz-storage-class", "x-amz-website-redirect-location"]
        for (field, value) in current.allHeaderFields {
            guard let name = (field as? String)?.lowercased(), let value = value as? String,
                  preserved.contains(name) || name.hasPrefix("x-amz-meta-") else { continue }
            metadata[name] = value
        }
        guard current.value(forHTTPHeaderField: "Content-Encoding") == nil,
              (current.value(forHTTPHeaderField: "x-amz-tagging-count") ?? "0") == "0" else {
            throw SFTPError.failed("Encoded or tagged objects cannot be edited in place. Your changes are saved locally.")
        }
        if let encryption = current.value(forHTTPHeaderField: "x-amz-server-side-encryption") {
            guard encryption == "AES256" else {
                throw SFTPError.failed("This object's encryption settings require a separate upload. Your changes are saved locally.")
            }
            metadata["x-amz-server-side-encryption"] = encryption
        }
        return try await put(snapshot, at: file.path, replacing: file, progress: nil, metadata: metadata)
    }

    func upload(_ local: URL, to remoteDirectory: String) async throws {
        try await put(local, at: RemotePath.join(remoteDirectory, local.lastPathComponent), replacing: nil, progress: nil)
    }

    /// The PUT or multipart completion publishes the final key directly. The
    /// SFTP temporary directory + rename sequence would require copy/delete.
    @discardableResult
    func put(_ local: URL, at path: String, replacing existing: RemoteFile?, progress: Progress?,
             metadata: [String: String] = [:]) async throws -> String? {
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
        let stream = try FileHandle(forReadingFrom: local)
        defer { try? stream.close() }
        let changed = SFTPError.failed("The source changed during upload. Please retry.")
        let chunk = 16 * 1024 * 1024
        if version.size <= chunk {
            let data = try stream.read(upToCount: chunk) ?? Data()
            guard data.count == version.size, LocalFileVersion(local) == version else { throw changed }
            let headers = objectHeaders.merging(condition) { _, required in required }
            let (_, result) = try await send("PUT", target, headers: headers, body: data, delegate: S3TaskDelegate(progress))
            return result.value(forHTTPHeaderField: "ETag")
        }
        guard version.size <= Int64(chunk) * 10_000 else { throw SFTPError.failed("File exceeds the multipart upload limit.") }
        let (created, _) = try await send("POST", target, query: ["uploads": ""], headers: objectHeaders)
        guard let uploadID = try Self.xml(created).childValue("UploadId"), !uploadID.isEmpty else {
            throw SFTPError.failed("The storage server did not start a multipart upload.")
        }
        let query = ["uploadId": uploadID]
        do {
            let manifest = XMLElement(name: "CompleteMultipartUpload")
            var offset: Int64 = 0
            var number = 1
            while offset < version.size {
                try Task.checkCancellation()
                let length = min(chunk, Int(version.size - offset))
                guard let part = try stream.read(upToCount: length), part.count == length else { throw changed }
                let (_, response) = try await send("PUT", target, query: ["uploadId": uploadID, "partNumber": String(number)],
                                                   body: part, delegate: S3TaskDelegate(progress, offset: offset))
                guard let tag = response.value(forHTTPHeaderField: "ETag") else {
                    throw SFTPError.failed("Missing ETag for part \(number).")
                }
                let item = XMLElement(name: "Part")
                item.addChild(XMLElement(name: "PartNumber", stringValue: String(number)))
                item.addChild(XMLElement(name: "ETag", stringValue: tag))
                manifest.addChild(item)
                offset += Int64(length)
                number += 1
            }
            guard LocalFileVersion(local) == version else { throw changed }
            var headers = condition
            headers["content-type"] = "application/xml"
            let (response, _) = try await send("POST", target, query: query, headers: headers,
                                               body: Data(manifest.xmlString.utf8))
            // Completion can return an Error document with HTTP 200.
            let result = try Self.xml(response)
            guard result.name == "CompleteMultipartUploadResult" else {
                throw SFTPError.failed("The server did not complete the multipart upload.")
            }
            return result.childValue("ETag")
        } catch {
            // Cancellation of the parent must not prevent release of uploaded parts.
            await Task { _ = try? await send("DELETE", target, query: query) }.value
            throw error
        }
    }
}
