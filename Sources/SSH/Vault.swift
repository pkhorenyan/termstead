import Foundation
import Security

/// A session stores a reference only. The login and the address stay together
/// in Keychain so an imported session cannot change where credentials go.
struct VaultReference: Codable, Hashable, Sendable {
    var path: String
    var field: String = "password"
    var profileID: UUID
    var usernameField: String? = nil
    var signingRole: String? = nil

    var signsKey: Bool { signingRole != nil }

    var valid: Bool {
        let parts = path.components(separatedBy: "/")
        if let signingRole {
            return parts.allSatisfy(VaultProfile.validComponent) && VaultProfile.validComponent(signingRole)
        }
        return parts.count >= 2 && parts.allSatisfy(VaultProfile.validComponent)
            && !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct VaultProfile: Codable, Sendable, Hashable {
    static let account = "vault:profile"
    var id = UUID()
    var address = ""
    var username = ""
    var credential = ""
    var useToken = false

    var name: String? = nil
    var authMount: String? = nil
    var oidcRole: String? = nil
    var usesOIDC: Bool { oidcRole != nil }
    var mount: String { authMount ?? (usesOIDC ? "oidc" : "userpass") }
    var caCertificate: Data? = nil
    var title: String { name ?? address }

    static func profiles(in keychain: KeychainStore = .shared) -> [Self] {
        readProfiles(in: keychain) ?? []
    }

    static func readProfiles(in keychain: KeychainStore = .shared) -> [Self]? {
        guard let value = keychain.secret(for: account) else { return nil }
        let data = Data(value.utf8)
        let decoder = JSONDecoder()
        if let profiles = try? decoder.decode([Self].self, from: data) { return profiles }
        return (try? decoder.decode(Self.self, from: data)).map { [$0] }
    }

    static func save(_ profiles: [Self], in keychain: KeychainStore = .shared) -> Bool {
        let safe = profiles.map { profile in
            var profile = profile
            if profile.usesOIDC { profile.credential = "" }
            return profile
        }
        guard let data = try? JSONEncoder().encode(safe) else { return false }
        return keychain.set(String(decoding: data, as: UTF8.self), for: account)
    }

    struct LoginValues {
        var password: String = ""
        var username: String? = nil
        var certificate: String? = nil
    }

    static func resolve(_ reference: VaultReference, keychain: KeychainStore, lab: VaultProfile? = nil,
                        keyPath: String? = nil, user: String? = nil) async throws -> LoginValues {
        guard let profile = lab ?? profiles(in: keychain).first(where: { $0.id == reference.profileID }) else {
            throw Failure.profile
        }
        return try await profile.credentials(for: reference, keyPath: keyPath, user: user)
    }

    static func certificateData(_ data: Data) -> Data? {
        var der = data
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN CERTIFICATE-----") {
            let parts = text.components(separatedBy: "-----BEGIN CERTIFICATE-----")
            guard parts.count == 2, let end = parts[1].range(of: "-----END CERTIFICATE-----"),
                  let decoded = Data(base64Encoded: parts[1][..<end.lowerBound].filter { !$0.isWhitespace })
            else { return nil }
            der = decoded
        }
        return SecCertificateCreateWithData(nil, der as CFData) == nil ? nil : der
    }

    static func validComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." &&
            value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || [45, 46, 95].contains($0) }
    }

    var endpoint: URL? {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = input.contains("://") ? input : "https://" + input
        guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty,
              !host.contains(where: \.isWhitespace), parts.percentEncodedHost?.contains("%") == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/"].contains(parts.path), (1...65535).contains(parts.port ?? 8200),
              parts.scheme == "https" || (parts.scheme == "http" && host == "127.0.0.1" && parts.port == 8200)
        else { return nil }
        return parts.url
    }

    var valid: Bool {
        guard endpoint != nil, Self.validComponent(mount) else { return false }
        if let oidcRole { return !useToken && Self.validComponent(oidcRole) }
        return !credential.isEmpty && (useToken || Self.validComponent(username))
    }

    enum Failure: String, LocalizedError {
        case oidc = "Vault OIDC sign-in failed. Check the role, mount and redirect URI."
        case callback = "Cannot listen on localhost:8250. Close other Vault sign-in windows and try again."
        case timeout = "Vault sign-in timed out. Try again."
        case browser = "Could not open the sign-in page in your browser."
        case profile = "Vault profile missing. Select a profile in Session settings."
        case tls = "Vault TLS verification failed. Check the server certificate."
        case login = "Vault rejected the username or password."
        case token = "Vault token invalid, expired or missing permission."
        case publicKey = "Choose a private key with a matching .pub file."
        case signing = "Vault could not sign this key. Check the SSH mount, role and username."
        case username = "The username key is missing or its value is invalid."
        case field = "The password key is missing or its value is invalid."
        case configuration = "Check the Vault profile and secret path in Settings."
        case denied = "Vault denied access. Check your login and the policy for this secret."
        case missing = "Vault could not find this KV v2 secret."
        case unavailable = "Could not reach Vault. Check the address and TLS certificate."
        case invalid = "Vault returned an invalid response."
        var errorDescription: String? { rawValue }
    }

    struct Login: Decodable {
        struct Auth: Decodable {
            let client_token: String
            let lease_duration: Int?
        }
        let auth: Auth
    }

    private struct SignedKey: Decodable {
        struct Payload: Decodable { let signed_key: String }
        let data: Payload
    }

    private struct Secret: Decodable {
        struct Payload: Decodable { let data: [String: Value] }
        struct Value: Decodable {
            let string: String?
            init(from decoder: any Decoder) throws {
                string = try? decoder.singleValueContainer().decode(String.self)
            }
        }
        let data: Payload
    }

    func credentials(for reference: VaultReference, keyPath: String? = nil,
                     user: String? = nil) async throws -> LoginValues {
        guard reference.valid, reference.profileID == id else { throw Failure.configuration }
        return try await read(reference, keyPath: keyPath, user: user)
    }

    func testConnection() async throws {
        _ = try await read(nil)
    }

    private func read(_ reference: VaultReference?, keyPath: String? = nil,
                      user: String? = nil) async throws -> LoginValues {
        if usesOIDC {
            guard valid else { throw Failure.configuration }
            let token = try await VaultOIDC.shared.token(for: self)
            try Task.checkCancellation()
            var authenticated = self
            authenticated.oidcRole = nil
            authenticated.useToken = true
            authenticated.credential = token
            do {
                return try await authenticated.readWithToken(reference, keyPath: keyPath, user: user)
            } catch Failure.token {
                if reference != nil {
                    do { _ = try await authenticated.readWithToken(nil, keyPath: nil, user: nil) }
                    catch Failure.token {
                        await VaultOIDC.shared.invalidate(self, token: token)
                        throw Failure.token
                    }
                    throw Failure.denied
                }
                await VaultOIDC.shared.invalidate(self, token: token)
                throw Failure.token
            }
        }
        return try await readWithToken(reference, keyPath: keyPath, user: user)
    }

    private func readWithToken(_ reference: VaultReference?, keyPath: String?, user: String?) async throws -> LoginValues {
        guard valid, let endpoint else { throw Failure.configuration }
        let client = makeClient()
        defer { client.finishTasksAndInvalidate() }

        func request(_ path: String, token: String? = nil, payload: [String: String]? = nil) async throws -> Data {
            var request = URLRequest(url: endpoint.appendingPathComponent("v1/" + path))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token {
                guard token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalid }
                request.setValue(token, forHTTPHeaderField: "X-Vault-Token")
            } else {
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(["password": credential])
            }
            if let payload {
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(payload)
            }
            let result = try await Self.send(request, client: client)
            switch (result.1 as? HTTPURLResponse)?.statusCode {
            case 200: return result.0
            case 400, 401, 403:
                if token == nil { throw Failure.login }
                if payload != nil && (result.1 as? HTTPURLResponse)?.statusCode == 400 { throw Failure.signing }
                throw useToken ? Failure.token : Failure.denied
            case 404: throw Failure.missing
            default: throw Failure.invalid
            }
        }

        let token: String
        if useToken {
            token = credential
        } else {
            let data = try await request("auth/" + mount + "/login/" + username)
            guard let login = try? JSONDecoder().decode(Login.self, from: data) else { throw Failure.invalid }
            token = login.auth.client_token
        }
        guard let reference else {
            if useToken { _ = try await request("auth/token/lookup-self", token: token) }
            return LoginValues()
        }
        if let role = reference.signingRole {
            guard let keyPath, let user, !user.isEmpty else { throw Failure.configuration }
            let path = (keyPath as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path + ".pub")),
                  data.count < 65536, let publicKey = String(data: data, encoding: .utf8),
                  let type = publicKey.split(separator: " ").first,
                  type.hasPrefix("ssh-") || type.hasPrefix("ecdsa-") || type.hasPrefix("sk-")
            else { throw Failure.publicKey }
            let fields = publicKey.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, let key = Data(base64Encoded: String(fields[1])),
                  key.starts(with: [0, 0, 0, UInt8(clamping: type.utf8.count)] + type.utf8)
            else { throw Failure.publicKey }
            let response = try await request("\(reference.path)/sign/\(role)", token: token,
                                             payload: ["public_key": "\(type) \(fields[1])", "valid_principals": user])
            guard let signed = try? JSONDecoder().decode(SignedKey.self, from: response).data.signed_key,
                  signed.contains("-cert-v01@openssh.com ") else { throw Failure.signing }
            return LoginValues(certificate: signed)
        }
        let parts = reference.path.split(separator: "/", maxSplits: 1)
        let data = try await request("\(parts[0])/data/\(parts[1])", token: token)
        guard let secret = try? JSONDecoder().decode(Secret.self, from: data) else { throw Failure.invalid }
        guard let value = secret.data.data[reference.field]?.string, !value.isEmpty,
              !value.contains(where: \.isNewline), !value.contains("\0") else { throw Failure.field }
        var login = LoginValues(password: value)
        if let field = reference.usernameField {
            guard let name = secret.data.data[field]?.string, !name.isEmpty,
                  !name.contains(where: \.isNewline), !name.contains("\0") else { throw Failure.username }
            login.username = name
        }
        return login
    }

    func makeClient() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: NoRedirect(caCertificate: caCertificate), delegateQueue: nil)
    }

    static func send(_ request: URLRequest, client: URLSession) async throws -> (Data, URLResponse) {
        do { return try await client.data(for: request) }
        catch let error as URLError where (-1206 ... -1200).contains(error.errorCode) { throw Failure.tls }
        catch { throw Failure.unavailable }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        let caCertificate: Data?
        init(caCertificate: Data?) { self.caCertificate = caCertificate }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard let caCertificate, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            guard let ca = SecCertificateCreateWithData(nil, caCertificate as CFData),
                  SecTrustSetAnchorCertificates(trust, [ca] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
