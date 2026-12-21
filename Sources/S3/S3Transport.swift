import Foundation

/// Created per login. A tunnel resolves the signed host (including the bucket
/// for virtual-host addressing) on the last hop. No fallback to a direct route.
final class S3Transport: @unchecked Sendable {
    typealias Route = @MainActor @Sendable (String, Int) async throws -> String
    private let route: Route?
    private let lock = NSLock()
    private var idle: [UnsafeMutableRawPointer] = []
    private static let initialized = curl_global_init(Int(CURL_GLOBAL_DEFAULT)) == CURLE_OK

    init(route: Route? = nil) { self.route = route }

    deinit { for handle in idle { curl_easy_cleanup(handle) } }

    struct Slice: Sendable {
        let url: URL
        let offset: Int64
        let length: Int
        let digest: String
    }

    struct TransientFailure: Error {
        let message: String
        let beforeSending: Bool
    }

    /// The callbacks run synchronously on the thread doing the transfer.
    private final class Response {
        var data = Data()
        var fields: [String: String] = [:]
        let cancelled: Progress
        let progress: Progress?
        let offset: Int64
        init(_ progress: Progress?, offset: Int64, cancelled: Progress) {
            self.cancelled = cancelled
            self.progress = progress
            self.offset = offset
        }
        static func from(_ pointer: UnsafeMutableRawPointer?) -> Response {
            Unmanaged<Response>.fromOpaque(pointer!).takeUnretainedValue()
        }
    }

    func perform(_ request: URLRequest, slice: Slice?, progress: Progress?, offset: Int64) async throws
        -> (Data, HTTPURLResponse) {
        guard let url = request.url, let host = url.host, let method = request.httpMethod else {
            throw URLError(.badURL)
        }
        let socket = try await route?(host, url.port ?? (url.scheme == "https" ? 443 : 80))
        let cancelled = Progress(totalUnitCount: 1)
        let result = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await BlockingWork.run { [self] in
                guard Self.initialized, let handle = lock.withLock({ idle.popLast() }) ?? curl_easy_init() else {
                    throw URLError(.cannotLoadFromNetwork)
                }
                var headers: UnsafeMutablePointer<curl_slist>?
                var file: UnsafeMutablePointer<FILE>?
                defer {
                    curl_easy_reset(handle)
                    if let file { fclose(file) }
                    curl_slist_free_all(headers)
                    lock.withLock {
                        if idle.count < 4 { idle.append(handle) } else { curl_easy_cleanup(handle) }
                    }
                }
                if let slice {
                    let fd = open(slice.url.path, O_RDONLY | O_NOFOLLOW)
                    guard fd >= 0 else { throw SFTPError.failed("Cannot open the upload source.") }
                    file = fdopen(fd, "rb")
                    if file == nil { close(fd) }
                    guard let file, fseeko(file, slice.offset, SEEK_SET) == 0 else {
                        throw SFTPError.failed("Cannot read the upload source.")
                    }
                }
                var lines = (request.allHTTPHeaderFields ?? [:]).map { "\($0.key): \($0.value)" }
                lines.append("Expect:")
                if request.value(forHTTPHeaderField: "Content-Type") == nil { lines.append("Content-Type:") }
                for line in lines {
                    guard !line.contains("\r"), !line.contains("\n"), !line.utf8.contains(0),
                          let next = curl_slist_append(headers, line) else { throw URLError(.badServerResponse) }
                    headers = next
                }
                let response = Response(progress, offset: offset, cancelled: cancelled)
                let body = request.httpBody ?? Data()
                var status = 0
                let code = body.withUnsafeBytes { bytes in
                    ts_s3_perform(handle, url.absoluteString, method, socket, headers, bytes.baseAddress,
                                  slice?.length ?? bytes.count, file, { pointer, size, count, context in
                        let response = Response.from(context)
                        let n = size * count
                        guard let pointer, response.data.count + n <= 32 * 1024 * 1024 else { return 0 }
                        response.data.append(UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self), count: n)
                        return n
                    }, { pointer, size, count, context in
                        let n = size * count
                        guard let pointer else { return 0 }
                        let line = String(decoding: UnsafeRawBufferPointer(start: pointer, count: n), as: UTF8.self)
                        let response = Response.from(context)
                        if line.hasPrefix("HTTP/") { response.fields.removeAll() }
                        else if let colon = line.firstIndex(of: ":") {
                            response.fields[String(line[..<colon])] = line[line.index(after: colon)...]
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        return n
                    }, { context, _, received, _, sent in
                        let response = Response.from(context)
                        response.progress?.completedUnitCount = response.offset + Int64(max(received, sent))
                        return response.cancelled.isCancelled ? 1 : 0
                    }, Unmanaged.passUnretained(response).toOpaque(), &status)
                }
                guard code == CURLE_OK else {
                    try Task.checkCancellation()
                    let message = "S3: " + String(cString: curl_easy_strerror(code))
                    switch code {
                    case CURLE_COULDNT_RESOLVE_HOST, CURLE_COULDNT_CONNECT:
                        throw TransientFailure(message: message, beforeSending: true)
                    case CURLE_OPERATION_TIMEDOUT, CURLE_SEND_ERROR, CURLE_RECV_ERROR, CURLE_GOT_NOTHING,
                         CURLE_PARTIAL_FILE, CURLE_HTTP2, CURLE_HTTP2_STREAM:
                        throw TransientFailure(message: message, beforeSending: false)
                    default:
                        throw SFTPError.failed(message)
                    }
                }
                guard let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                 headerFields: response.fields) else { throw URLError(.badServerResponse) }
                return (response.data, http)
            }
        } onCancel: { cancelled.cancel() }
        try Task.checkCancellation()
        return result
    }
}
