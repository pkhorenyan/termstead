import Foundation
import CryptoKit

struct S3Options: Codable, Hashable, Sendable {
    enum Addressing: String, Codable, CaseIterable, Identifiable, Sendable {
        case auto = "Auto", path = "Path", virtual = "Virtual host"
        var id: Self { self }
    }

    var bucket = ""
    var region = "us-east-1"
    var addressing: Addressing = .auto
    var anonymous: Bool? = nil
    var isAnonymous: Bool { anonymous == true }

    static func secretAccount(_ id: UUID) -> String { "s3:\(id.uuidString):secret" }
    static func tokenAccount(_ id: UUID) -> String { "s3:\(id.uuidString):token" }

    static func endpoint(_ input: String) -> URLComponents? {
        let address = input.contains("://") ? input : "https://" + input
        guard var parts = URLComponents(string: address), let host = parts.host, !host.isEmpty,
              parts.url != nil, parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, ["", "/"].contains(parts.path),
              (1...65535).contains(parts.port ?? 443),
              parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else { return nil }
        parts.host = host.lowercased()
        parts.path = ""
        return parts
    }

    static func validBucket(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && !name.hasPrefix(".") &&
        !name.hasSuffix(".") && !name.contains("..") &&
        name.utf8.allSatisfy { letters.contains($0) || $0 == 46 || $0 == 95 }
    }

    private static let letters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-".utf8)
    var valid: Bool {
        !region.isEmpty && region.utf8.allSatisfy(Self.letters.contains) &&
        (bucket.isEmpty || Self.validBucket(bucket)) && (!isAnonymous || !bucket.isEmpty)
    }
}

struct S3Signer: Sendable {
    let endpoint: URLComponents
    let options: S3Options
    let accessKey: String
    let secret: String
    let token: String

    init(endpoint: String, options: S3Options, accessKey: String, secret: String, token: String = "") throws {
        guard let address = S3Options.endpoint(endpoint), options.valid else {
            throw SFTPError.failed("Check the S3 endpoint, region and bucket in Session Settings.")
        }
        guard options.isAnonymous || (!accessKey.isEmpty && !secret.isEmpty &&
              (accessKey + token).utf8.allSatisfy({ (33...126).contains($0) })) else {
            throw SFTPError.failed("Enter your S3 access key and secret in Session Settings.")
        }
        self.endpoint = address
        self.options = options
        self.accessKey = options.isAnonymous ? "" : accessKey
        self.secret = options.isAnonymous ? "" : secret
        self.token = options.isAnonymous ? "" : token
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved)!
    }

    static func copySource(bucket: String, key: String, versionID: String? = nil) -> String {
        let path = "/" + encode(bucket) + "/" + key.components(separatedBy: "/").map(encode).joined(separator: "/")
        return path + (versionID.map { "?versionId=" + encode($0) } ?? "")
    }

    // S3 signs the exact percent-encoded key, including literal '+' and '%' bytes.
    private func address(bucket: String, key: String) throws -> URLComponents {
        var url = endpoint
        guard let host = endpoint.host, bucket.isEmpty || S3Options.validBucket(bucket) else {
            throw SFTPError.failed("Invalid S3 address.")
        }
        let virtual = options.addressing == .virtual || (options.addressing == .auto &&
            host.hasSuffix(".amazonaws.com") && !bucket.contains("."))
        var path = "/"
        if !bucket.isEmpty {
            if virtual { url.host = bucket + "." + host }
            else { path += Self.encode(bucket) + "/" }
        }
        path += key.components(separatedBy: "/").map(Self.encode).joined(separator: "/")
        url.percentEncodedPath = path
        return url
    }

    private static func parameters(_ query: [String: String]) -> String {
        query.map { encode($0.key) + "=" + encode($0.value) }.sorted().joined(separator: "&")
    }

    private func timestamp(_ date: Date) -> (stamp: String, scope: String) {
        let stamp = date.ISO8601Format(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
        return (stamp, "\(stamp.prefix(8))/\(options.region)/s3/aws4_request")
    }

    // The recipient makes a plain GET. Only the original endpoint's Host
    // header is signed, even when our own connection uses an SSH tunnel.
    func presignedDownloadURL(bucket: String, key: String, expiresIn: Int, date: Date = Date()) throws -> URL {
        guard !options.isAnonymous else { throw SFTPError.failed("Signed links require credentials.") }
        guard !bucket.isEmpty, !key.isEmpty, (1...604_800).contains(expiresIn) else {
            throw SFTPError.failed("Choose a file and an expiration of up to seven days.")
        }
        var url = try address(bucket: bucket, key: key)
        // Browsers omit default ports from Host.
        if url.port == (url.scheme == "https" ? 443 : 80) { url.port = nil }
        guard let host = url.url?.host else { throw SFTPError.failed("Invalid S3 endpoint.") }
        let authority = host + (url.port.map { ":\($0)" } ?? "")
        let (stamp, scope) = timestamp(date)
        var query = ["X-Amz-Algorithm": "AWS4-HMAC-SHA256",
                     "X-Amz-Credential": "\(accessKey)/\(scope)",
                     "X-Amz-Date": stamp, "X-Amz-Expires": String(expiresIn),
                     "X-Amz-SignedHeaders": "host"]
        if !token.isEmpty { query["X-Amz-Security-Token"] = token }
        let parameters = Self.parameters(query)
        let message = ["GET", url.percentEncodedPath, parameters, "host:\(authority)\n", "host", "UNSIGNED-PAYLOAD"]
            .joined(separator: "\n")
        url.percentEncodedQuery = parameters + "&X-Amz-Signature=" + signature(message, stamp: stamp, scope: scope)
        guard let target = url.url else { throw SFTPError.failed("Invalid S3 endpoint.") }
        return target
    }

    func request(_ method: String, bucket: String, key: String, query: [String: String] = [:],
                 headers: [String: String] = [:], body: Data = Data(), payloadDigest: String? = nil, date: Date = Date()) throws -> URLRequest {
        var url = try address(bucket: bucket, key: key)
        let parameters = Self.parameters(query)
        if !parameters.isEmpty { url.percentEncodedQuery = parameters }
        guard let target = url.url, let hostname = target.host else { throw SFTPError.failed("Invalid S3 endpoint.") }
        if options.isAnonymous {
            guard method == "GET" || method == "HEAD" else {
                throw SFTPError.failed("Anonymous S3 sessions are read-only.")
            }
            var request = URLRequest(url: target)
            request.httpMethod = method
            request.allHTTPHeaderFields = headers
            return request
        }
        let (stamp, scope) = timestamp(date)
        let digest = payloadDigest ?? SHA256.hash(data: body).s3Hex
        var fields = headers
        fields["host"] = hostname + (target.port.map { ":\($0)" } ?? "")
        fields["x-amz-date"] = stamp
        fields["x-amz-content-sha256"] = digest
        if !token.isEmpty { fields["x-amz-security-token"] = token }
        let names = fields.keys.sorted()
        let signed = names.joined(separator: ";")
        let canonical = names.map { "\($0):\(fields[$0]!)\n" }.joined()
        let message = [method, url.percentEncodedPath, parameters, canonical, signed, digest].joined(separator: "\n")
        let signature = signature(message, stamp: stamp, scope: scope)
        fields["Authorization"] = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signed), Signature=\(signature)"
        var request = URLRequest(url: target)
        request.httpMethod = method
        request.allHTTPHeaderFields = fields
        if method == "PUT" || method == "POST" { request.httpBody = body }
        return request
    }

    private func signature(_ message: String, stamp: String, scope: String) -> String {
        let day = String(stamp.prefix(8))
        let hash = SHA256.hash(data: Data(message.utf8)).s3Hex
        func mac(_ text: String, with key: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key)))
        }
        let signingKey = [day, options.region, "s3", "aws4_request"].reduce(Data(("AWS4" + secret).utf8)) {
            mac($1, with: $0)
        }
        return mac("AWS4-HMAC-SHA256\n\(stamp)\n\(scope)\n\(hash)", with: signingKey).s3Hex
    }
}

extension Sequence where Element == UInt8 {
    var s3Hex: String { map { String(format: "%02x", $0) }.joined() }
}
