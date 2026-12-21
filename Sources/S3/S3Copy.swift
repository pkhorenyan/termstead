import Foundation

extension S3Client {
    private struct CopyItem {
        let source: Object
        let destination: Object
        let tag: String
        let size: Int64
    }

    /// S3 has no atomic rename. Capture exact keys, including empty markers,
    /// copy and verify the whole selection before conditionally deleting any.
    func copy(_ file: RemoteFile, to path: String, move: Bool, progress: Progress? = nil) async throws {
        let destination = try object(path)
        let source = try object(file.path)
        let directory = file.kind == .directory
        let root = directory ? try resolve(file.path) : source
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
            let prefix = root.key + "/"
            var query = ["list-type": "2", "prefix": prefix, "encoding-type": "url"]
            var tokens = Set<String>()
            repeat {
                let (body, _) = try await send("GET", Object(bucket: root.bucket, key: ""), query: query)
                let page = try Self.xml(body)
                let malformed = SFTPError.failed("Incomplete S3 folder listing. No files moved.")
                guard page.name == "ListBucketResult" else { throw malformed }
                for entry in page.elements(forName: "Contents") {
                    guard var key = entry.childValue("Key"), let tag = entry.childValue("ETag"),
                          let size = entry.childValue("Size").flatMap(Int64.init), size >= 0 else { throw malformed }
                    if page.childValue("EncodingType") == "url" {
                        guard let decoded = key.removingPercentEncoding else { throw malformed }
                        key = decoded
                    }
                    guard key.utf8.starts(with: prefix.utf8),
                          !key.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw malformed }
                    let suffix = String(decoding: key.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
                    items.append(CopyItem(source: Object(bucket: root.bucket, key: key),
                                          destination: Object(bucket: destination.bucket, key: destination.key + "/" + suffix),
                                          tag: tag, size: size))
                }
                guard page.childValue("IsTruncated") == "true" else { break }
                guard let token = page.childValue("NextContinuationToken"), !token.isEmpty,
                      tokens.insert(token).inserted else { throw malformed }
                query["continuation-token"] = token
            } while true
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
        // Some S3-compatible services ignore preconditions. Recheck each
        // source immediately before submitting its conditional delete.
        for (item, _) in copied.reversed() {
            do {
                let (_, head) = try await send("HEAD", item.source)
                guard head.value(forHTTPHeaderField: "ETag") == item.tag else {
                    throw SFTPError.failed("The source changed.")
                }
                try await send("DELETE", item.source, headers: ["if-match": item.tag])
            } catch {
                throw SFTPError.failed("Copied, but some originals may remain. \(Self.reason(error))")
            }
        }
    }

    private static func reason(_ error: any Error) -> String {
        (error as? SFTPError)?.description ?? error.localizedDescription
    }

    private func copyObject(_ item: CopyItem, progress: Progress?) async throws -> String {
        var headers = ["x-amz-copy-source": S3Signer.copySource(bucket: item.source.bucket, key: item.source.key),
                       "x-amz-copy-source-if-match": item.tag]
        let failure = SFTPError.failed("The server did not confirm the copy.")
        if item.size <= 5_000_000_000 {
            headers["if-none-match"] = "*"
            let (body, _) = try await send("PUT", item.destination, headers: headers)
            let result = try Self.xml(body)
            guard result.name == "CopyObjectResult", let tag = result.childValue("ETag"), !tag.isEmpty else { throw failure }
            return tag
        }

        let (_, head) = try await send("HEAD", item.source, headers: ["if-match": item.tag])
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
            return try await complete(item.destination, id: id, tags: tags, condition: ["if-none-match": "*"])
        } catch {
            await abort(item.destination, id: id)
            throw error
        }
    }
}
