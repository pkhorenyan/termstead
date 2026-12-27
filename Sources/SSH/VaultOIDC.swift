import AppKit
import Network

/// A browser sign-in is shared by tabs using the same profile. Only the
/// configuration is persisted. An expired token is discarded before reuse.
actor VaultOIDC {
    static let shared = VaultOIDC()
    struct Access: Sendable {
        let value: String
        let expires: Date
    }

    // Display names and the spelling of an implicit HTTPS URL can change
    // when a draft is saved. Only share a login within the same trust context.
    struct Key: Hashable, Sendable {
        let id: UUID
        let endpoint: URL?
        let mount: String
        let role: String?
        let ca: Data?

        init(_ profile: VaultProfile) {
            id = profile.id
            endpoint = profile.endpoint
            mount = profile.mount
            role = profile.oidcRole
            ca = profile.caCertificate
        }
    }

    private typealias Waiter = CheckedContinuation<String, any Error>
    private var tokens: [Key: Access] = [:]
    private var waiters: [Key: [UUID: Waiter]] = [:]
    private var queue: [VaultProfile] = []
    private var active: (key: Key, task: Task<Void, Never>)?
    private let login: @Sendable (VaultProfile) async throws -> Access

    init(login: @escaping @Sendable (VaultProfile) async throws -> Access = VaultOIDC.authenticate) {
        self.login = login
    }

    func expiration(for profile: VaultProfile) -> Date? {
        tokens = tokens.filter { $0.value.expires > Date() }
        return tokens[Key(profile)]?.expires
    }

    func token(for profile: VaultProfile) async throws -> String {
        try Task.checkCancellation()
        let key = Key(profile)
        if expiration(for: profile) != nil, let access = tokens[key] { return access.value }
        let id = UUID()
        let token = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: Waiter) in
                if waiters[key] == nil { queue.append(profile) }
                waiters[key, default: [:]][id] = waiter
                startNext()
            }
        } onCancel: {
            Task { await self.cancel(key, id: id) }
        }
        try Task.checkCancellation()
        return token
    }

    // Only one browser flow can own the registered callback port. Even
    // after cancellation, wait for the listener to unwind before advancing.
    private func startNext() {
        guard active == nil, !queue.isEmpty else { return }
        let profile = queue.removeFirst()
        let key = Key(profile)
        let task = Task {
            let result: Result<Access, any Error>
            do { result = .success(try await login(profile)) }
            catch { result = .failure(error) }
            if !Task.isCancelled, let listeners = waiters.removeValue(forKey: key) {
                if case .success(let access) = result { tokens[key] = access }
                for waiter in listeners.values { waiter.resume(with: result.map(\.value)) }
            }
            active = nil
            startNext()
        }
        active = (key, task)
    }

    private func cancel(_ key: Key, id: UUID) {
        guard let waiter = waiters[key]?.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        if waiters[key]?.isEmpty == true { stop(key) }
    }

    private func stop(_ key: Key) {
        queue.removeAll { Key($0) == key }
        if active?.key == key { active?.task.cancel() }
        if let listeners = waiters.removeValue(forKey: key) {
            for waiter in listeners.values { waiter.resume(throwing: CancellationError()) }
        }
    }

    func invalidate(_ profile: VaultProfile, token: String) {
        let key = Key(profile)
        if tokens[key]?.value == token { tokens[key] = nil }
    }

    func discardChangedLogins(previous: [VaultProfile], current: [VaultProfile]) {
        let retained = Set(current.filter(\.usesOIDC).map(Key.init))
        for profile in previous where profile.usesOIDC && !retained.contains(Key(profile)) {
            signOut(profile)
        }
    }

    func signOut(_ profile: VaultProfile) {
        let key = Key(profile)
        tokens[key] = nil
        stop(key)
    }

    private struct Authorization: Decodable {
        struct Payload: Decodable { let auth_url: URL }
        let data: Payload
    }

    static let redirect = "http://localhost:8250/oidc/callback"

    private static func authenticate(_ profile: VaultProfile) async throws -> Access {
        typealias Failure = VaultProfile.Failure
        guard let endpoint = profile.endpoint, let role = profile.oidcRole else { throw Failure.configuration }
        let client = profile.makeClient()
        defer { client.finishTasksAndInvalidate() }
        let base = endpoint.appendingPathComponent("v1/auth/\(profile.mount)/oidc")
        let nonce = UUID().uuidString
        var request = URLRequest(url: base.appendingPathComponent("auth_url"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["role": role, "redirect_uri": redirect, "client_nonce": nonce])
        let (data, response) = try await VaultProfile.send(request, client: client)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let url = try? JSONDecoder().decode(Authorization.self, from: data).data.auth_url,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.host != nil,
              parts.scheme == "https" || (endpoint.scheme == "http" && parts.scheme == "http" &&
                                          ["localhost", "127.0.0.1"].contains(parts.host ?? "")),
              let state = parts.queryItems?.first(where: { $0.name == "state" })?.value, !state.isEmpty,
              let providerNonce = parts.queryItems?.first(where: { $0.name == "nonce" })?.value,
              !providerNonce.isEmpty,
              parts.queryItems?.first(where: { $0.name == "redirect_uri" })?.value == redirect
        else { throw Failure.oidc }

        try Task.checkCancellation()
        let code = try await VaultCallback.wait(url: url, state: state)
        var callback = URLComponents(url: base.appendingPathComponent("callback"), resolvingAgainstBaseURL: false)
        callback?.queryItems = [
            URLQueryItem(name: "state", value: state), URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "nonce", value: providerNonce), URLQueryItem(name: "client_nonce", value: nonce)
        ]
        guard let target = callback?.url else { throw Failure.oidc }
        let (result, status) = try await VaultProfile.send(URLRequest(url: target), client: client)
        guard (status as? HTTPURLResponse)?.statusCode == 200,
              let auth = try? JSONDecoder().decode(VaultProfile.Login.self, from: result).auth,
              !auth.client_token.isEmpty else { throw Failure.oidc }
        try Task.checkCancellation()
        let ttl = auth.lease_duration ?? 0
        return Access(value: auth.client_token, expires: ttl > 0 ? Date().addingTimeInterval(Double(ttl)) : .distantFuture)
    }
}

/// Accept only the expected browser redirect on the IPv4 loopback interface.
/// The provider code is exchanged by Vault, never sent back to the browser.
enum VaultCallback {
    private enum Event: Sendable {
        case ready
        case code(String)
    }

    static func wait(url: URL, state: String) async throws -> String {
        typealias Failure = VaultProfile.Failure
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 8250)
        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch { throw Failure.callback }
        let queue = DispatchQueue(label: "Termstead.VaultOIDC")
        let (events, continuation) = AsyncThrowingStream<Event, any Error>.makeStream()
        listener.stateUpdateHandler = { status in
            switch status {
            case .ready: continuation.yield(.ready)
            case .failed, .waiting: continuation.finish(throwing: Failure.callback)
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            receive(connection, state: state, data: Data(), events: continuation)
        }
        listener.start(queue: queue)
        let timeout = Task {
            try await Task.sleep(for: .seconds(180))
            continuation.finish(throwing: Failure.timeout)
        }
        defer {
            timeout.cancel()
            listener.cancel()
            continuation.finish()
        }
        for try await event in events {
            switch event {
            case .ready:
                try Task.checkCancellation()
                guard await MainActor.run(body: { NSWorkspace.shared.open(url) }) else { throw Failure.browser }
            case .code(let value): return value
            }
        }
        throw CancellationError()
    }

    private static func receive(_ connection: NWConnection, state: String, data: Data,
                                events: AsyncThrowingStream<Event, any Error>.Continuation) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { chunk, _, complete, error in
            guard let chunk, error == nil else { connection.cancel(); return }
            let bytes = data + chunk
            guard bytes.count <= 16384 else { connection.cancel(); return }
            guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete { connection.cancel() }
                else { receive(connection, state: state, data: bytes, events: events) }
                return
            }
            let line = String(decoding: bytes.prefix { $0 != 13 }, as: UTF8.self)
            let fields = line.split(separator: " ")
            guard fields.count == 3, fields[0] == "GET",
                  let parts = URLComponents(string: String(fields[1])), parts.path == "/oidc/callback",
                  let query = parts.queryItems, query.filter({ $0.name == "state" }).count == 1,
                  query.first(where: { $0.name == "state" })?.value == state else {
                reply(connection, accepted: false)
                return
            }
            guard query.filter({ $0.name == "code" }).count == 1,
                  let code = query.first(where: { $0.name == "code" })?.value, !code.isEmpty,
                  !query.contains(where: { $0.name == "error" }) else {
                reply(connection, accepted: false)
                events.finish(throwing: VaultProfile.Failure.oidc)
                return
            }
            reply(connection, accepted: true)
            events.yield(.code(code))
            events.finish()
        }
    }

    private static func reply(_ connection: NWConnection, accepted: Bool) {
        let text = accepted ? "Return to Termstead to finish signing in." : "Invalid sign-in request."
        let status = accepted ? "200 OK" : "400 Bad Request"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n\(text)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
