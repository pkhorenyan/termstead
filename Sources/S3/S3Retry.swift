import Foundation

/// Retry one request at a time, keeping the transfer's range, preconditions
/// and multipart checkpoint intact.
struct S3Retry {
    let canReplay: Bool
    private let conditionalWrite: Bool

    init(method: String, query: [String: String], headers: [String: String]) {
        // A numbered part replaces only that part of the same unfinished upload.
        // Other mutations may already have succeeded if the response was lost.
        canReplay = method == "GET" || method == "HEAD" ||
            (method == "PUT" && query["uploadId"] != nil && query["partNumber"] != nil)
        conditionalWrite = method == "PUT" && (headers["if-none-match"] == "*" || headers["if-match"] != nil)
    }

    func allows(status: Int) -> Bool {
        switch status {
        case 429, 503: canReplay || conditionalWrite
        case 408, 500, 502, 504: canReplay
        default: false
        }
    }

    static func delay(_ retries: Int, retryAfter: String? = nil, now: Date = Date()) -> TimeInterval? {
        guard retries < 2 else { return nil }
        let backoff = (retries == 0 ? 0.5 : 1.0) * Double.random(in: 0.8...1.2)
        guard let retryAfter else { return backoff }
        let minimum: TimeInterval
        if let seconds = TimeInterval(retryAfter), seconds.isFinite, seconds >= 0 {
            minimum = seconds
        } else {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            guard let date = format.date(from: retryAfter) else { return backoff }
            minimum = date.timeIntervalSince(now)
        }
        // Don't block the queue indefinitely or retry sooner than requested.
        return minimum <= 30 ? max(minimum, backoff) : nil
    }
}
