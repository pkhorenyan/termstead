import Foundation
import Testing
@testable import Termstead

struct VaultOIDCTests {
    private actor Provider {
        var calls = 0
        var busy = false
        var overlap = false

        func login(_ profile: VaultProfile) async throws -> VaultOIDC.Access {
            if busy { overlap = true }
            busy = true
            defer { busy = false }
            calls += 1
            try await Task.sleep(for: .milliseconds(100))
            return .init(value: profile.id.uuidString, expires: Date().addingTimeInterval(60))
        }
    }

    @Test func oneBrowserAtATimeAndSharedLoginSurvivesClosingOneTab() async throws {
        let provider = Provider()
        let oidc = VaultOIDC(login: provider.login)
        let first = VaultProfile(address: "vault.example", oidcRole: "one")
        let second = VaultProfile(address: "vault.example", oidcRole: "two")
        let tab = Task { try await oidc.token(for: first) }
        let other = Task { try await oidc.token(for: second) }
        let duplicate = Task { try await oidc.token(for: first) }
        try await Task.sleep(for: .milliseconds(20))
        duplicate.cancel()
        await #expect(throws: CancellationError.self) { try await duplicate.value }
        #expect(try await tab.value == first.id.uuidString)
        #expect(try await other.value == second.id.uuidString)
        #expect(await provider.calls == 2)
        #expect(await provider.overlap == false)
        var saved = first
        saved.name = "Production"
        saved.address = "https://vault.example"
        #expect(await oidc.expiration(for: saved) != nil)
        await oidc.signOut(saved)
        #expect(await oidc.expiration(for: first) == nil)
        #expect(await oidc.expiration(for: second) != nil)
    }

    @Test func profileEditsPreserveOnlyTheSameLoginContext() async throws {
        let provider = Provider()
        let oidc = VaultOIDC(login: provider.login)
        let old = VaultProfile(address: "vault.example", oidcRole: "one")
        var renamed = old
        renamed.name = "Production"
        renamed.address = "https://vault.example"
        _ = try await oidc.token(for: old)
        await oidc.discardChangedLogins(previous: [old], current: [renamed])
        #expect(await oidc.expiration(for: renamed) != nil)
        var moved = renamed
        moved.id = UUID()
        moved.address = "https://other.example"
        _ = try await oidc.token(for: moved)
        await oidc.discardChangedLogins(previous: [renamed], current: [moved])
        #expect(await oidc.expiration(for: old) == nil)
        #expect(await oidc.expiration(for: moved) != nil)
        await oidc.discardChangedLogins(previous: [moved], current: [])
        #expect(await oidc.expiration(for: moved) == nil)
    }

    @Test func lastTabCancelsBrowserAndLateResultCannotPopulateCache() async throws {
        let (events, signal) = AsyncStream<String>.makeStream()
        let oidc = VaultOIDC { _ in
            signal.yield("started")
            do { try await Task.sleep(for: .seconds(2)) }
            catch { signal.yield("cancelled") }
            signal.finish()
            return .init(value: "late", expires: .distantFuture)
        }
        let profile = VaultProfile(address: "vault.example", oidcRole: "one")
        let tab = Task { try await oidc.token(for: profile) }
        var iterator = events.makeAsyncIterator()
        let started = await iterator.next()
        try #require(started == "started")
        tab.cancel()
        await #expect(throws: CancellationError.self) { try await tab.value }
        let cancelled = await iterator.next()
        #expect(cancelled == "cancelled")
        #expect(await oidc.expiration(for: profile) == nil)
    }
}
