import Foundation
import CryptoKit

/// Never forward a signed request (in particular its session token) to a redirect.
final class S3TaskDelegate: NSObject, URLSessionDownloadDelegate {
    let progress: Progress?
    let offset: Int64

    init(_ progress: Progress? = nil, offset: Int64 = 0) {
        self.progress = progress
        self.offset = offset
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress?.completedUnitCount = offset + totalBytesSent
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress?.completedUnitCount = totalBytesWritten
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

struct S3Client: FileSource {
    let signer: S3Signer
    let isLocal = false
    var showsBuckets: Bool { signer.options.bucket.isEmpty }

    private static let transport: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 86400
        return URLSession(configuration: config)
    }()

    struct Object: Sendable {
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
        let value = try resolve(path)
        guard !value.bucket.isEmpty, !value.key.isEmpty else {
            throw SFTPError.failed("Open a bucket first. Bucket operations are not supported.")
        }
        return value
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
            case 301, 307: hint = "Check your endpoint and region."
            case 401, 403: hint = "Check the keys, region and permissions. If listing buckets is denied, specify a bucket."
            case 409, 412: hint = "The destination changed. Refresh and retry."
            default: hint = ""
            }
            throw SFTPError.failed("S3 \(http.statusCode) \(code.prefix(80)) \(hint)")
        }
        return http
    }

    @discardableResult
    func send(_ method: String, _ target: Object, query: [String: String] = [:], headers: [String: String] = [:],
              body: Data = Data(), delegate: S3TaskDelegate = S3TaskDelegate()) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let request = try signer.request(method, bucket: target.bucket, key: target.key,
                                         query: query, headers: headers, body: body)
        let (data, response) = try await Self.transport.data(for: request, delegate: delegate)
        return (data, try Self.check(response, data))
    }

    static func xml(_ data: Data) throws -> XMLElement {
        guard !data.isEmpty, data.range(of: Data("<!DOCTYPE".utf8)) == nil,
              let root = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]).rootElement() else {
            throw SFTPError.failed("Invalid S3 response.")
        }
        return root
    }

    func list(_ path: String) async throws -> (path: String, files: [RemoteFile]) {
        let folder = try resolve(path)
        let prefix = folder.key.isEmpty ? "" : folder.key + "/"
        let directory = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        var files: [RemoteFile] = []
        var query = folder.bucket.isEmpty ? [:] : ["list-type": "2", "prefix": prefix, "delimiter": "/", "encoding-type": "url"]
        var tokens = Set<String>()
        var names = Set<String>()
        while true {
            let (body, _) = try await send("GET", Object(bucket: folder.bucket, key: ""), query: query)
            let page = try Self.page(body, directory: directory, prefix: prefix, buckets: folder.bucket.isEmpty)
            for entry in page.files {
                guard names.insert(entry.name).inserted else {
                    throw SFTPError.failed("Several S3 keys map to “\(entry.name)”. This folder cannot be represented safely.")
                }
                files.append(entry)
            }
            guard let next = page.next else { break }
            guard !next.isEmpty, tokens.insert(next).inserted else { throw SFTPError.failed("Invalid S3 pagination.") }
            query["continuation-token"] = next
        }
        return (directory, files)
    }

    static func page(_ body: Data, directory: String, prefix: String, buckets: Bool) throws
        -> (files: [RemoteFile], next: String?) {
        let root = try xml(body)
        let malformed = SFTPError.failed("Unexpected S3 listing. Check the endpoint and bucket.")
        guard root.name == (buckets ? "ListAllMyBucketsResult" : "ListBucketResult") else { throw malformed }
        let encoded = root.childValue("EncodingType") == "url"
        let date = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var files: [RemoteFile] = []
        func add(_ node: XMLElement, _ tag: String, folder: Bool) throws {
            guard var key = node.childValue(tag) else { throw malformed }
            if encoded {
                guard let decoded = key.removingPercentEncoding else { throw malformed }
                key = decoded
            }
            if !buckets && !folder && key == prefix { return } // folder marker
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
            return (files, root.childValue("ContinuationToken"))
        }
        for node in root.elements(forName: "CommonPrefixes") { try add(node, "Prefix", folder: true) }
        for node in root.elements(forName: "Contents") { try add(node, "Key", folder: false) }
        let next = root.childValue("NextContinuationToken")
        if root.childValue("IsTruncated") == "true", next == nil { throw malformed }
        return (files, next)
    }

    func download(_ remote: String, recursive: Bool, to directory: URL, as name: String) async throws {
        try await fetch(remote, recursive: recursive, to: directory, as: name, progress: nil)
    }

    /// The GET response identifies the exact bytes opened, even if the listing was stale.
    @discardableResult
    func fetch(_ remote: String, recursive: Bool, to directory: URL, as name: String, progress: Progress?) async throws -> String? {
        try Task.checkCancellation()
        let source = try object(remote)
        guard Self.validComponent(name) else { throw SFTPError.failed("Invalid download name.") }
        let destination = directory.appendingPathComponent(name, isDirectory: recursive)
        if recursive {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            for file in try await list(remote).files {
                try await download(file.path, recursive: file.kind == .directory, to: destination, as: file.name)
            }
            return nil
        }
        let request = try signer.request("GET", bucket: source.bucket, key: source.key,
                                         headers: ["accept-encoding": "identity"])
        let (temp, response) = try await Self.transport.download(for: request, delegate: S3TaskDelegate(progress))
        defer { try? FileManager.default.removeItem(at: temp) }
        let http = try Self.check(response, Data())
        let length = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize
        if let expected = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init),
           length != expected {
            throw SFTPError.failed("The downloaded object size does not match the server response.")
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temp, to: destination)
        return http.value(forHTTPHeaderField: "ETag")
    }

    func makeDirectory(_ path: String) async throws {
        var target = try object(path)
        target.key += "/"
        try await send("PUT", target, headers: ["if-none-match": "*"])
    }

    func removeDirectory(_ path: String) async throws {
        var target = try object(path)
        guard try await list(path).files.isEmpty else { throw SFTPError.failed("Only empty folders can be deleted.") }
        target.key += "/"
        try await send("DELETE", target)
    }

    func removeFile(_ path: String) async throws { try await send("DELETE", object(path)) }

    func rename(_ path: String, to newPath: String) async throws {
        throw SFTPError.failed("S3 objects cannot be moved in Termstead yet.")
    }

    func replace(_ remote: String, with local: URL, matching expectedContents: SHA256Digest?) async throws {
        throw SFTPError.failed("Replacing an S3 object requires confirmation and its original ETag.")
    }
}

extension XMLElement {
    func childValue(_ tag: String) -> String? { elements(forName: tag).first?.stringValue }
}
