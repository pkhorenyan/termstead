import Testing
@testable import Termstead

struct AgentKeysTests {
    @Test func preservesFingerprintLinesInAgentOrder() {
        let first = "256 SHA256:abc build key (ED25519)"
        let second = "4096 SHA256:def deploy@example.org (RSA)"
        #expect(AgentKeys.parse(status: 0, output: "\(first)\n\(second)\n") == .keys([first, second]))
    }

    @Test func distinguishesAnEmptyAgentFromAnError() {
        #expect(AgentKeys.parse(status: 1, output: "The agent has no identities.\n") == .empty)
        #expect(AgentKeys.parse(status: 1, output: "agent refused operation\n") == .unavailable)
        #expect(AgentKeys.parse(status: 2, output: "") == .unavailable)
        #expect(AgentKeys.parse(status: 0, output: "") == .unavailable)
    }
}
