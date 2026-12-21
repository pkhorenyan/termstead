import Foundation
import CryptoKit

struct S3Client: FileSource {
    let signer: S3Signer
    let isLocal = false
    var showsBuckets: Bool { signer.options.bucket.isEmpty }

    let transport: S3Transport
    private let routeIdentity: [JumpHost]?
    init(signer: S3Signer, route: S3Transport.Route? = nil, jumps: [JumpHost] = []) {
        self.signer = signer
        routeIdentity = route == nil ? [] : (jumps.isEmpty ? nil : jumps)
        transport = S3Transport(route: route)
    }

    /// Bucket scope may differ. Never assume that identical private DNS
    /// names behind different SSH routes point to the same storage.
    func canCopyDirectly(from source: S3Client) -> Bool {
        if transport === source.transport { return true }
        let other = source.signer
        return routeIdentity != nil && routeIdentity == source.routeIdentity &&
            signer.options.isAnonymous == other.options.isAnonymous && signer.endpoint == other.endpoint && signer.options.region == other.options.region &&
            signer.options.addressing == other.options.addressing &&
            signer.accessKey == other.accessKey && signer.token == other.token &&
            signer.secret.utf8.elementsEqual(other.secret.utf8)
    }

    struct Object: Sendable, Equatable {
        var bucket: String
        var key: String
    }

    // A configured bucket is the root, even for an absolute path typed by the user.
    func resolve(_ path: String) throws -> Object {
        guard path.hasPrefix("/") else { throw SFTPError.failed("Enter an absolute path starting with /.") }
        var pieces = path.dropFirst().components(separatedBy: "/")
        if pieces.last == "" { pieces.removeLast() }
        guard pieces.allSatisfy(Self.validComponent) else { throw SFTPError.failed("Unsupported S3 path.") }
        var bucket = signer.options.bucket
        if showsBuckets, !pieces.isEmpty { bucket = pieces.removeFirst() }
        guard bucket.isEmpty || S3Options.validBucket(bucket) else { throw SFTPError.failed("Invalid bucket name.") }
        return Object(bucket: bucket, key: pieces.joined(separator: "/"))
    }

    static func validComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    func object(_ path: String) throws -> Object {
        var value = try resolve(path)
        guard !value.bucket.isEmpty, !value.key.isEmpty else {
            throw SFTPError.failed("Open a bucket first.")
        }
        if path.hasSuffix("/") { value.key += "/" }
        return value
    }

    func presignedDownloadURL(for file: RemoteFile, expiresIn: Int) throws -> URL {
        guard file.kind == .file else { throw SFTPError.failed("Select a file to share.") }
        let target = try object(file.path)
        return try signer.presignedDownloadURL(bucket: target.bucket, key: target.key, expiresIn: expiresIn)
    }

    func home() async throws -> String { "/" }
    func terminalDirectory() async -> String? { nil }
    func isDirectory(_ path: String) async -> Bool { (try? await list(path)) != nil }

    static func check(_ response: URLResponse, _ body: Data) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else {
            let code = (try? xml(body))?.childValue("Code") ?? ""
            let hint: String
            switch http.statusCode {
            case 409 where code.hasPrefix("BucketAlready"): hint = "Choose a different bucket name."
            case 400 where code.contains("LocationConstraint"): hint = "Check that the region matches this endpoint."
            case 301, 307: hint = "Check your endpoint and region."
            case 401, 403: hint = "Check the keys, region and permissions. If listing buckets is denied, specify a bucket."
            case 409, 412: hint = "The object changed. Refresh and retry."
            default: hint = ""
            }
            throw SFTPError.failed("S3 \(http.statusCode) \(code.prefix(80)) \(hint)")
        }
        return http
    }

    @discardableResult
    func send(_ method: String, _ target: Object, query: [String: String] = [:], headers: [String: String] = [:],
              body: Data = Data(), progress: Progress? = nil, offset: Int64 = 0,
              slice: S3Transport.Slice? = nil) async throws -> (Data, HTTPURLResponse) {
        let retry = S3Retry(method: method, query: query, headers: headers)
        var retries = 0
        while true {
            try Task.checkCancellation()
            let request = try signer.request(method, bucket: target.bucket, key: target.key,
                                             query: query, headers: headers, body: body, payloadDigest: slice?.digest)
            let delay: TimeInterval
            do {
                let (data, response) = try await transport.perform(request, slice: slice, progress: progress, offset: offset)
                guard retry.allows(status: response.statusCode),
                      let wait = S3Retry.delay(retries, retryAfter: response.value(forHTTPHeaderField: "Retry-After")) else {
                    if headers["x-amz-copy-source"] != nil, [403, 405, 501].contains(response.statusCode) {
                        throw CopyRejected(status: response.statusCode)
                    }
                    return (data, try Self.check(response, data))
                }
                delay = wait
            } catch let failure as S3Transport.TransientFailure {
                guard failure.beforeSending || retry.canReplay, let wait = S3Retry.delay(retries) else {
                    throw SFTPError.failed(failure.message)
                }
                delay = wait
            }
            retries += 1
            try await Task.sleep(for: .seconds(delay))
        }
    }

    static func xml(_ data: Data) throws -> XMLElement {
        guard !data.isEmpty, data.range(of: Data("<!DOCTYPE".utf8)) == nil,
              let root = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]).rootElement() else {
            throw SFTPError.failed("Invalid S3 response.")
        }
        return root
    }

    func list(_ path: String) async throws -> (path: String, files: [RemoteFile]) {
        try await list(path, requireFolder: false)
    }

    func list(_ path: String, requireFolder: Bool) async throws -> (path: String, files: [RemoteFile]) {
        let folder = try resolve(path)
        let prefix = folder.key.isEmpty ? "" : folder.key + "/"
        let directory = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        var files: [RemoteFile] = []
        var query = folder.bucket.isEmpty ? [:] : ["list-type": "2", "prefix": prefix, "delimiter": "/", "encoding-type": "url"]
        var tokens = Set<String>()
        var names: [String: Int] = [:]
        var payload: RemoteFile?
        var hasMarker = false
        while true {
            let (body, _) = try await send("GET", Object(bucket: folder.bucket, key: ""), query: query)
            let page = try Self.page(body, directory: directory, prefix: prefix, buckets: folder.bucket.isEmpty)
            hasMarker = hasMarker || page.hasMarker
            for entry in page.files {
                if entry.kind == .file && entry.path.hasSuffix("/") { payload = entry; continue }
                var item = entry
                // A prefix and an object may share the same visible name. Keep
                // the slash on the folder so selection and actions stay distinct.
                if let index = names[entry.name] {
                    guard files[index].kind != entry.kind,
                          files[index].name.utf8.elementsEqual(entry.name.utf8) else {
                        throw SFTPError.failed("Several keys map to the same file name.")
                    }
                    if item.kind == .directory { item.path += "/" }
                    else { files[index].path += "/" }
                }
                names[item.name] = files.count
                files.append(item)
            }
            guard let next = page.next else { break }
            guard !next.isEmpty, tokens.insert(next).inserted else { throw SFTPError.failed("Invalid S3 pagination.") }
            query["continuation-token"] = next
        }
        if var payload {
            var n = 1
            while names[payload.name] != nil { n += 1; payload.name = "Folder object (\(n))" }
            files.insert(payload, at: 0)
        }
        // A missing prefix and an empty folder both have no visible children.
        // Only the latter has a zero-byte object named exactly like the prefix.
        if requireFolder && !prefix.isEmpty && files.isEmpty && !hasMarker {
            throw SFTPError.failed("The S3 folder no longer exists. Refresh and retry.")
        }
        return (directory, files)
    }

    static func page(_ body: Data, directory: String, prefix: String, buckets: Bool) throws
        -> (files: [RemoteFile], next: String?, hasMarker: Bool) {
        let root = try xml(body)
        let malformed = SFTPError.failed("Unexpected S3 listing. Check the endpoint and bucket.")
        guard root.name == (buckets ? "ListAllMyBucketsResult" : "ListBucketResult") else { throw malformed }
        let encoded = root.childValue("EncodingType") == "url"
        let date = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var files: [RemoteFile] = []
        var hasMarker = false
        func add(_ node: XMLElement, _ tag: String, folder: Bool) throws {
            guard var key = node.childValue(tag) else { throw malformed }
            if encoded {
                guard let decoded = key.removingPercentEncoding else { throw malformed }
                key = decoded
            }
            if !buckets && !folder && key.utf8.elementsEqual(prefix.utf8) {
                // A trailing slash does not imply a disposable folder marker.
                guard let size = Int64(node.childValue("Size") ?? ""), size >= 0 else { throw malformed }
                if size == 0 {
                    hasMarker = true
                } else {
                    files.append(RemoteFile(name: "Folder object", path: directory + "/", kind: .file,
                                            size: size, modified: precise.date(from: node.childValue("LastModified") ?? ""),
                                            permissions: "", owner: "", group: "", eTag: node.childValue("ETag")))
                }
                return
            }
            guard key.utf8.starts(with: prefix.utf8) else { throw malformed }
            var name = String(decoding: key.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
            if folder && !buckets && name.hasSuffix("/") { name.removeLast() }
            guard validComponent(name), !buckets || S3Options.validBucket(name) else {
                throw SFTPError.failed("This S3 folder contains an unsupported key.")
            }
            let time = node.childValue(buckets ? "CreationDate" : "LastModified") ?? ""
            let size = Int64(node.childValue("Size") ?? "0") ?? 0
            files.append(RemoteFile(name: name, path: RemotePath.join(directory, name),
                                    kind: folder ? .directory : .file, size: size,
                                    modified: precise.date(from: time) ?? date.date(from: time),
                                    permissions: "", owner: "", group: "", eTag: node.childValue("ETag")))
        }
        if buckets {
            for node in root.elements(forName: "Buckets").first?.elements(forName: "Bucket") ?? [] {
                try add(node, "Name", folder: true)
            }
            return (files, root.childValue("ContinuationToken"), false)
        }
        for node in root.elements(forName: "CommonPrefixes") { try add(node, "Prefix", folder: true) }
        for node in root.elements(forName: "Contents") { try add(node, "Key", folder: false) }
        let next = root.childValue("NextContinuationToken")
        if root.childValue("IsTruncated") == "true", next == nil { throw malformed }
        return (files, next, hasMarker)
    }

    func download(_ remote: String, recursive: Bool, to directory: URL, as name: String) async throws {
        try await fetch(remote, recursive: recursive, to: directory, as: name, progress: nil)
    }

    /// The GET response identifies the exact bytes opened, even if the listing was stale.
    @discardableResult
    func fetch(_ remote: String, recursive: Bool, to directory: URL, as name: String, progress: Progress?) async throws -> String? {
        try Task.checkCancellation()
        let source = try object(recursive && remote.hasSuffix("/") ? String(remote.dropLast()) : remote)
        guard Self.validComponent(name) else { throw SFTPError.failed("Invalid download name.") }
        let destination = directory.appendingPathComponent(name, isDirectory: recursive)
        if recursive {
            let children = try await list(remote, requireFolder: true).files
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            for file in children {
                try await download(file.path, recursive: file.kind == .directory, to: destination, as: file.name)
            }
            return nil
        }
        let (_, http) = try await send("HEAD", source)
        guard let size = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init), size >= 0 else {
            throw SFTPError.failed("Missing S3 object size.")
        }
        let tag = http.value(forHTTPHeaderField: "ETag")
        let temporary = directory.appendingPathComponent(".termstead-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let actual = try await downloadParts(source, size: size, tag: tag, to: temporary, offset: 0, progress: progress)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return actual
    }

    static let downloadBlockSize: Int64 = 16 * 1024 * 1024

    /// Append only complete, validated ranges. Never splice two versions together.
    @discardableResult
    func downloadParts(_ source: Object, size: Int64, tag: String?, to url: URL, offset: Int64,
                       progress: Progress?, versionID: String? = nil) async throws -> String? {
        let chunk = Self.downloadBlockSize
        guard size >= 0, offset >= 0, offset <= size,
              (size <= chunk && offset == 0) || tag?.isEmpty == false else {
            throw SFTPError.failed("Missing ETag for a ranged download.")
        }
        let fd = open(url.path, O_WRONLY | O_NOFOLLOW | (offset == 0 ? O_CREAT | O_EXCL : O_APPEND), 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        guard try output.seekToEnd() == offset else { throw SFTPError.failed("The partial file changed.") }
        var position = offset
        var actual: String?
        repeat {
            let count = min(chunk, size - position)
            let (bytes, received) = try await readBlock(source, size: size, tag: tag, position: position,
                                                        count: count, progress: progress, versionID: versionID)
            actual = received
            try Task.checkCancellation()
            try output.write(contentsOf: bytes)
            position += count
        } while position < size
        try output.close()
        return actual
    }

    func readBlock(_ source: Object, size: Int64, tag: String?, position: Int64,
                   count: Int64, progress: Progress? = nil, versionID: String? = nil) async throws -> (Data, String?) {
        var headers = ["accept-encoding": "identity"]
        if let tag { headers["if-match"] = tag }
        let range = "\(position)-\(position + count - 1)"
        if count != size { headers["range"] = "bytes=" + range }
        let query = versionID.map { ["versionId": $0] } ?? [:]
        let (bytes, response) = try await send("GET", source, query: query, headers: headers, progress: progress, offset: position)
        let actual = response.value(forHTTPHeaderField: "ETag")
        guard versionID == nil || response.value(forHTTPHeaderField: "x-amz-version-id") == versionID,
              bytes.count == count, tag == nil || actual == tag,
              count == size || (response.statusCode == 206 &&
                  response.value(forHTTPHeaderField: "Content-Range") == "bytes \(range)/\(size)") else {
            throw SFTPError.failed("The S3 object changed or the server returned an invalid range.")
        }
        return (bytes, actual)
    }

    func makeDirectory(_ path: String) async throws {
        var target = try object(path)
        target.key += "/"
        try await send("PUT", target, headers: ["if-none-match": "*"])
    }

    func removeDirectory(_ path: String) async throws {
        var target = try object(path.hasSuffix("/") ? String(path.dropLast()) : path)
        guard try await list(path).files.isEmpty else { throw SFTPError.failed("Only empty folders can be deleted.") }
        target.key += "/"
        let (_, marker) = try await send("HEAD", target)
        guard marker.value(forHTTPHeaderField: "Content-Length") == "0",
              let tag = marker.value(forHTTPHeaderField: "ETag"), !tag.isEmpty else {
            throw SFTPError.failed("The folder object contains data or cannot be verified.")
        }
        try await send("DELETE", target, headers: ["if-match": tag])
    }

    func removeFile(_ path: String) async throws { try await send("DELETE", object(path)) }

    func rename(_ path: String, to newPath: String) async throws {
        let items = try await list(RemotePath.parent(of: path)).files
        guard let file = items.first(where: { $0.path == path }) else {
            throw SFTPError.failed("The source changed. Refresh and retry.")
        }
        try await copy(file, to: newPath, move: true)
    }

    func replace(_ remote: String, with local: URL, matching expectedContents: SHA256Digest?) async throws {
        throw SFTPError.failed("Replacing an S3 object requires confirmation and its original ETag.")
    }
}

extension XMLElement {
    func childValue(_ tag: String) -> String? { elements(forName: tag).first?.stringValue }
}
