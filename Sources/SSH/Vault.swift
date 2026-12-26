import Foundation

/// A session stores a reference only. The login and the address stay together
/// in Keychain so an imported session cannot change where credentials go.
struct VaultReference: Codable, Hashable, Sendable {
    var path: String
    var field: String = "password"
    var profileID: UUID

    var valid: Bool {
        let parts = path.components(separatedBy: "/")
        return parts.count >= 2 && parts.allSatisfy(VaultProfile.validComponent)
            && !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct VaultProfile: Codable, Sendable, Equatable {
    static let account = "vault:profile"
    var id = UUID()
    var address = ""
    var username = ""
    var credential = ""
    var useToken = false

    var name: String? = nil
    var title: String { name ?? address }

    static func profiles(in keychain: KeychainStore = .shared) -> [Self] {
        guard let value = keychain.secret(for: account) else { return [] }
        let data = Data(value.utf8)
        let decoder = JSONDecoder()
        if let profiles = try? decoder.decode([Self].self, from: data) { return profiles }
        return (try? decoder.decode(Self.self, from: data)).map { [$0] } ?? []
    }

    static func save(_ profiles: [Self], in keychain: KeychainStore = .shared) -> Bool {
        guard let data = try? JSONEncoder().encode(profiles) else { return false }
        return keychain.set(String(decoding: data, as: UTF8.self), for: account)
    }

    static func resolve(_ reference: VaultReference, keychain: KeychainStore, lab: VaultProfile? = nil) async throws -> String {
        guard let profile = lab ?? profiles(in: keychain).first(where: { $0.id == reference.profileID }) else {
            throw Failure.profile
        }
        return try await profile.password(for: reference)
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
        endpoint != nil && !credential.isEmpty && (useToken || Self.validComponent(username))
    }

    enum Failure: String, LocalizedError {
        case profile = "Vault profile missing. Select a profile in Session settings."
        case tls = "Vault TLS verification failed. Check the server certificate."
        case login = "Vault rejected the username or password."
        case token = "Vault token invalid, expired or missing permission."
        case field = "The password field is missing or invalid."
        case configuration = "Check the Vault profile and secret path in Settings."
        case denied = "Vault denied access. Check your login and the policy for this secret."
        case missing = "Vault could not find this KV v2 secret."
        case unavailable = "Could not reach Vault. Check the address and TLS certificate."
        case invalid = "Vault returned an invalid response."
        var errorDescription: String? { rawValue }
    }

    private struct Login: Decodable {
        struct Auth: Decodable { let client_token: String }
        let auth: Auth
    }

    private struct Secret: Decodable {
        struct Payload: Decodable { let data: [String: Value] }
        struct Value: Decodable {
            let string: String?
            init(from decoder: Decoder) throws {
                string = try? decoder.singleValueContainer().decode(String.self)
            }
        }
        let data: Payload
    }

    func password(for reference: VaultReference) async throws -> String {
        guard reference.valid, reference.profileID == id else { throw Failure.configuration }
        return try await read(reference)
    }

    func testConnection() async throws {
        _ = try await read(nil)
    }

    private func read(_ reference: VaultReference?) async throws -> String {
        guard valid, let endpoint else { throw Failure.configuration }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let client = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { client.finishTasksAndInvalidate() }

        func request(_ path: String, token: String? = nil) async throws -> Data {
            var request = URLRequest(url: endpoint.appendingPathComponent("v1/" + path))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token {
                guard token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalid }
                request.setValue(token, forHTTPHeaderField: "X-Vault-Token")
            } else {
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(["password": credential])
            }
            let result: (Data, URLResponse)
            do { result = try await client.data(for: request) }
            catch let error as URLError where (-1206 ... -1200).contains(error.errorCode) { throw Failure.tls }
            catch { throw Failure.unavailable }
            switch (result.1 as? HTTPURLResponse)?.statusCode {
            case 200: return result.0
            case 400, 401, 403:
                if token == nil { throw Failure.login }
                throw useToken ? Failure.token : Failure.denied
            case 404: throw Failure.missing
            default: throw Failure.invalid
            }
        }

        let token: String
        if useToken {
            token = credential
        } else {
            let data = try await request("auth/userpass/login/" + username)
            guard let login = try? JSONDecoder().decode(Login.self, from: data) else { throw Failure.invalid }
            token = login.auth.client_token
        }
        guard let reference else {
            if useToken { _ = try await request("auth/token/lookup-self", token: token) }
            return ""
        }
        let parts = reference.path.split(separator: "/", maxSplits: 1)
        let data = try await request("\(parts[0])/data/\(parts[1])", token: token)
        guard let secret = try? JSONDecoder().decode(Secret.self, from: data) else { throw Failure.invalid }
        guard let value = secret.data.data[reference.field]?.string, !value.isEmpty,
              !value.contains(where: \.isNewline), !value.contains("\0") else { throw Failure.field }
        return value
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
