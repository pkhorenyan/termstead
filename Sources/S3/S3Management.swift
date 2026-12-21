import Foundation

extension S3Client {
    // Existing providers may allow legacy bucket names. Use portable DNS names
    // for creation without restricting access to existing buckets.
    static func validNewBucket(_ name: String) -> Bool {
        let alphanumeric = Set("abcdefghijklmnopqrstuvwxyz0123456789".utf8)
        guard (3...63).contains(name.utf8.count), name.utf8.allSatisfy({ alphanumeric.contains($0) || $0 == 45 || $0 == 46 }),
              !name.hasPrefix("xn--"), !name.hasSuffix("-s3alias"), !name.hasSuffix("--ol-s3"),
              !name.hasSuffix("--x-s3"), !name.hasSuffix(".mrap"), !name.hasSuffix("--table-s3") else { return false }
        let labels = name.components(separatedBy: ".")
        if labels.count == 4 && labels.allSatisfy({ UInt8($0) != nil }) { return false }
        return labels.allSatisfy { label in
            guard let first = label.utf8.first, let last = label.utf8.last else { return false }
            return alphanumeric.contains(first) && alphanumeric.contains(last)
        }
    }

    static func bucketConfiguration(region: String) throws -> Data {
        guard S3Options(region: region).valid else { throw SFTPError.failed("Enter a valid region.") }
        guard region != "us-east-1", region != "auto" else { return Data() }
        return Data("""
            <CreateBucketConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><LocationConstraint>\(region)</LocationConstraint></CreateBucketConfiguration>
            """.utf8)
    }

    func createBucket(named name: String, region: String) async throws {
        guard showsBuckets, Self.validNewBucket(name) else { throw SFTPError.failed("Invalid bucket name or session scope.") }
        let body = try Self.bucketConfiguration(region: region)
        // Creating a bucket we already own can reset its ACL on some endpoints.
        guard try await !list("/").files.contains(where: { $0.name == name }) else {
            throw SFTPError.failed("You already have a bucket with that name.")
        }
        let headers = body.isEmpty ? [:] : ["content-type": "application/xml"]
        try await send("PUT", Object(bucket: name, key: ""), headers: headers, body: body)
    }

    struct Properties: Sendable {
        let contentType: String?
        let storageClass: String?
        let encryption: String?
        let versionID: String?
        let metadata: [String: String]

        init(response: HTTPURLResponse, aws: Bool) {
            func value(_ name: String) -> String? {
                guard let text = response.value(forHTTPHeaderField: name), !text.isEmpty else { return nil }
                return text
            }
            contentType = value("Content-Type")
            storageClass = value("x-amz-storage-class") ?? (aws ? "STANDARD" : nil)
            encryption = value("x-amz-server-side-encryption") ?? value("x-amz-server-side-encryption-customer-algorithm")
            versionID = value("x-amz-version-id")
            var fields: [String: String] = [:]
            let prefix = "x-amz-meta-"
            for (key, value) in response.allHeaderFields {
                guard let key = (key as? String)?.lowercased(), key.hasPrefix(prefix),
                      key.count > prefix.count, let text = value as? String else { continue }
                fields[String(key.dropFirst(prefix.count))] = text
            }
            metadata = fields
        }
    }

    func properties(for file: RemoteFile) async throws -> Properties {
        guard file.kind == .file else { throw SFTPError.failed("Select an S3 object.") }
        let headers = file.eTag.map { ["if-match": $0] } ?? [:]
        let (_, head) = try await send("HEAD", object(file.path), headers: headers)
        if let tag = file.eTag, let current = head.value(forHTTPHeaderField: "ETag"), current != tag {
            throw SFTPError.failed("The object changed. Refresh the folder.")
        }
        return Properties(response: head, aws: signer.endpoint.host?.hasSuffix(".amazonaws.com") == true)
    }

    struct StoredObject: Sendable {
        let target: Object
        let tag: String
        let size: Int64

        var isFolderMarker: Bool { size == 0 && target.key.hasSuffix("/") }
    }

    /// List without a delimiter to capture exact keys, including hidden files,
    /// empty folder markers and trailing-slash keys with a payload.
    func contents(of folder: Object, progress: @Sendable (Int) async -> Void = { _ in }) async throws -> [StoredObject] {
        guard !folder.bucket.isEmpty, !folder.key.isEmpty else { throw SFTPError.failed("Select a folder inside a bucket.") }
        let prefix = folder.key + "/"
        var query = ["list-type": "2", "prefix": prefix, "encoding-type": "url"]
        var tokens = Set<String>()
        var items: [StoredObject] = []
        let malformed = SFTPError.failed("Incomplete S3 folder listing. Refresh and retry.")
        repeat {
            let (body, _) = try await send("GET", Object(bucket: folder.bucket, key: ""), query: query)
            let page = try Self.folderPage(body, bucket: folder.bucket, prefix: prefix)
            items.append(contentsOf: page.items)
            await progress(items.count)
            guard let token = page.next else { break }
            guard tokens.insert(token).inserted else { throw malformed }
            query["continuation-token"] = token
        } while true
        return items
    }

    static func folderPage(_ body: Data, bucket: String, prefix: String) throws
        -> (items: [StoredObject], next: String?) {
        let page = try Self.xml(body)
        let malformed = SFTPError.failed("Incomplete S3 folder listing. Refresh and retry.")
        let entries = page.elements(forName: "Contents")
        let next = page.childValue("NextContinuationToken")
        guard page.name == "ListBucketResult", page.elements(forName: "CommonPrefixes").isEmpty,
              let truncated = page.childValue("IsTruncated").flatMap(Bool.init),
              truncated ? (next?.isEmpty == false) : next == nil else { throw malformed }
        if let count = page.childValue("KeyCount"), Int(count) != entries.count { throw malformed }
        var items: [StoredObject] = []
        let encoded = page.childValue("EncodingType") == "url"
        for entry in entries {
            guard var key = entry.childValue("Key"), let tag = entry.childValue("ETag"), !tag.isEmpty, tag != "*",
                  let size = entry.childValue("Size").flatMap(Int64.init), size >= 0 else { throw malformed }
            if encoded {
                guard let decoded = key.removingPercentEncoding else { throw malformed }
                key = decoded
            }
            guard key.utf8.starts(with: prefix.utf8),
                  !key.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw malformed }
            items.append(StoredObject(target: Object(bucket: bucket, key: key), tag: tag, size: size))
        }
        return (items, next)
    }

    func storedObject(_ file: RemoteFile) throws -> StoredObject {
        guard file.kind == .file, let tag = file.eTag, !tag.isEmpty, tag != "*" else {
            throw SFTPError.failed("Cannot verify the selection. Refresh and retry.")
        }
        return StoredObject(target: try object(file.path), tag: tag, size: file.size)
    }

    /// Never substitute the newest ETag for the one the user selected.
    func verifiedHeaders(_ item: StoredObject, versionID: String? = nil) async throws -> HTTPURLResponse {
        guard !item.target.bucket.isEmpty, !item.target.key.isEmpty, !item.tag.isEmpty, item.tag != "*" else {
            throw SFTPError.failed("Cannot verify the object.")
        }
        let query = versionID.map { ["versionId": $0] } ?? [:]
        let (_, head) = try await send("HEAD", item.target, query: query, headers: ["if-match": item.tag])
        guard versionID == nil || head.value(forHTTPHeaderField: "x-amz-version-id") == versionID,
              head.value(forHTTPHeaderField: "ETag") == item.tag,
              head.value(forHTTPHeaderField: "Content-Length") == String(item.size) else {
            throw SFTPError.failed("An object changed. Refresh and retry.")
        }
        return head
    }

    /// Recheck before DELETE even on providers which ignore preconditions.
    func removeUnchanged(_ item: StoredObject) async throws {
        _ = try await verifiedHeaders(item)
        try await send("DELETE", item.target, headers: ["if-match": item.tag])
    }
}
