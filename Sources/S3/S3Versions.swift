import Foundation

extension S3Client {
    struct Version: Identifiable, Sendable {
        let key: String
        let versionID: String
        let latest: Bool
        let modified: Date
        let size: Int64
        let tag: String?
        var deleted: Bool { tag == nil }
        // Two keys can look identical after Unicode normalization.
        var id: Data { Data((key + "\0" + versionID).utf8) }
    }

    struct VersionCursor: Hashable, Sendable {
        let key: String
        let version: String?
    }

    struct VersionPage: Sendable {
        let entries: [Version]
        let next: VersionCursor?
    }

    /// The deleted view scans a prefix (including subfolders). Object history
    /// matches one exact key, even if other keys start with the same bytes.
    func versions(at path: String, deletedOnly: Bool = false, after cursor: VersionCursor? = nil) async throws -> VersionPage {
        let target = try deletedOnly ? resolve(path) : object(path)
        guard !target.bucket.isEmpty else { throw SFTPError.failed("Open a bucket first.") }
        let prefix = deletedOnly && !target.key.isEmpty ? target.key + "/" : target.key
        var query = ["versions": "", "encoding-type": "url", "prefix": prefix]
        if let cursor {
            query["key-marker"] = cursor.key
            query["version-id-marker"] = cursor.version
        }
        let (body, _) = try await send("GET", Object(bucket: target.bucket, key: ""), query: query)
        return try Self.versionPage(body, prefix: prefix, deletedOnly: deletedOnly)
    }

    static func versionPage(_ body: Data, prefix: String, deletedOnly: Bool) throws -> VersionPage {
        let root = try xml(body)
        let malformed = SFTPError.failed("Incomplete S3 version history. Refresh and retry.")
        guard root.name == "ListVersionsResult" else {
            throw SFTPError.failed("This S3 endpoint did not return version history.")
        }
        guard let truncated = root.childValue("IsTruncated").flatMap(Bool.init) else { throw malformed }
        let encoded = root.childValue("EncodingType") == "url"
        func decode(_ raw: String?) throws -> String {
            guard let raw, let key = encoded ? raw.removingPercentEncoding : raw,
                  !key.isEmpty, key.utf8.starts(with: prefix.utf8) else { throw malformed }
            return key
        }
        var next: VersionCursor?
        if truncated {
            let key = try decode(root.childValue("NextKeyMarker"))
            if deletedOnly || key.utf8.elementsEqual(prefix.utf8) {
                let version = root.childValue("NextVersionIdMarker")
                next = VersionCursor(key: key, version: version == "" ? nil : version)
            }
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let seconds = ISO8601DateFormatter()
        var entries: [Version] = []
        for child in root.children ?? [] {
            guard let node = child as? XMLElement, node.name == "Version" || node.name == "DeleteMarker" else { continue }
            let key = try decode(node.childValue("Key"))
            let marker = node.name == "DeleteMarker"
            guard let latest = node.childValue("IsLatest").flatMap(Bool.init) else { throw malformed }
            guard deletedOnly ? (latest && marker) : key.utf8.elementsEqual(prefix.utf8) else { continue }
            guard let id = node.childValue("VersionId"), !id.isEmpty,
                  let timestamp = node.childValue("LastModified"),
                  let date = fractional.date(from: timestamp) ?? seconds.date(from: timestamp) else { throw malformed }
            let tag = marker ? nil : node.childValue("ETag")
            let size: Int64
            if marker { size = 0 }
            else {
                guard let tag, !tag.isEmpty, tag != "*",
                      let bytes = node.childValue("Size").flatMap(Int64.init), bytes >= 0 else { throw malformed }
                size = bytes
            }
            entries.append(Version(key: key, versionID: id, latest: latest, modified: date, size: size, tag: tag))
        }
        return VersionPage(entries: entries, next: next)
    }

    func versionFile(_ version: Version, in path: String) throws -> RemoteFile {
        let target = try object(path)
        guard target.key.utf8.elementsEqual(version.key.utf8), let tag = version.tag else {
            throw SFTPError.failed("Select a file version to download.")
        }
        let name = path.hasSuffix("/") ? "Folder object" : RemotePath.name(of: path)
        // Unversioned endpoints can list a literal "null" but reject
        // ?versionId=null. A current unversioned download still pins its ETag.
        let id = version.latest && version.versionID == "null" ? nil : version.versionID
        return RemoteFile(name: name, path: path, kind: .file, size: version.size, modified: version.modified,
                          permissions: "", owner: "", group: "", eTag: tag, s3VersionID: id)
    }

    /// Publish a new version. Never delete a marker or replace a suspended
    /// bucket's null version. Recheck the latest version after confirmation.
    func restore(_ version: Version, at path: String, current: Version) async throws {
        let target = try object(path)
        guard !version.latest, let tag = version.tag, current.latest,
              version.key.utf8.elementsEqual(target.key.utf8), current.key.utf8.elementsEqual(target.key.utf8),
              current.id != version.id else { throw SFTPError.failed("Choose a previous file version.") }
        let (status, _) = try await send("GET", Object(bucket: target.bucket, key: ""), query: ["versioning": ""])
        guard try Self.xml(status).childValue("Status") == "Enabled" else {
            throw SFTPError.failed("Restore requires active bucket versioning. You can still download a version.")
        }
        let page = try await versions(at: path)
        guard page.entries.filter(\.latest).map(\.id) == [current.id] else {
            throw SFTPError.failed("The current version changed. Refresh the history and retry.")
        }
        let condition = current.tag.map { ["if-match": $0] } ?? ["if-none-match": "*"]
        let item = CopyItem(source: target, destination: target, tag: tag, size: version.size, versionID: version.versionID)
        _ = try await copyObject(item, progress: nil, condition: condition)
    }
}
