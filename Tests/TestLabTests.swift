import Foundation
import Testing
@testable import Termstead

/// The Docker test lab (`TestLab/lab.sh up`), connected to with the app's own
/// code and its own sample sessions. Skipped when the lab is not running.
///
/// This is where password authentication is covered: the local-sshd tests run
/// as the current user, who cannot check system passwords, while the lab's
/// user really has the password `lab`.
enum TestLab {
    static let isUp: Bool = {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(2202).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }()
}

@MainActor
@Suite(.serialized, .enabled(if: TestLab.isUp, "the Docker test lab is not running (TestLab/lab.sh up)"))
final class TestLabTests {
    private let directory: URL
    private let keychain = KeychainStore(service: "com.pavelkhorenyan.termstead.tests.\(UUID().uuidString)")
    private var accounts: [String] = []
    private let lab = SessionStore.testLab()

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termstead-lab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        for account in accounts { keychain.delete(account) }
        try? FileManager.default.removeItem(at: directory)
    }

    private var sessions: [String: Session] { Dictionary(uniqueKeysWithValues: lab.sessions.map { ($0.id, $0) }) }

    private func store(_ secret: String, for account: String) {
        keychain.set(secret, for: account)
        accounts.append(account)
    }

    /// The app's plan, with the test's own known_hosts on top so the real one
    /// is never touched. The agent is left out so only the chosen key is used.
    private func plan(_ id: String, sessions: [String: Session]? = nil) throws -> SSHLaunchPlan {
        let sessions = sessions ?? self.sessions
        // Tunnels 20000 ports up, so a tab of the same session left open in
        // a running Termstead cannot hold the ports the test reads.
        var session = sessions[id]!
        // A remote tunnel leading to one of those ports follows it.
        let listening = Set(session.forwards.compactMap(\.listenPort))
        session.forwards = session.forwards.map { forward in
            var moved = forward
            moved.listenPort = forward.listenPort.map { $0 + 20000 }
            if forward.kind == .remote, let port = forward.destinationPort, listening.contains(port) {
                moved.destinationPort = port + 20000
            }
            return moved
        }
        var plan = try SSHLaunch.plan(for: session, sessions: sessions)
        plan.config = """
        Host *
          StrictHostKeyChecking accept-new
          UserKnownHostsFile \(directory.appendingPathComponent("known_hosts").path)
          IdentityAgent none

        """ + plan.config
        return plan
    }

    private func screen(_ connection: Connection) -> String {
        String(decoding: connection.terminalView.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    /// Types the command every couple of seconds until its output shows up —
    /// input typed while ssh is still authenticating can be discarded.
    /// `then` runs on the live connection before it is closed.
    private func expectShell(on id: String, reaching host: String,
                             customPlan: SSHLaunchPlan? = nil, oneTimePassword: String? = nil,
                             then: ((Connection) async throws -> Void)? = nil) async throws {
        let connection = Connection(sessionID: id, title: id, address: "", keyDescription: "",
                                    keychain: keychain)
        if let session = sessions[id], session.vault != nil {
            connection.startVault(session, plan: try plan(id))
        } else {
            connection.start(try customPlan ?? plan(id), oneTimePassword: oneTimePassword)
        }
        defer { connection.close() }

        let marker = "SB_\(host)_OK"
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            connection.terminalView.send(txt: "echo SB_$(hostname)_OK\r")
            for _ in 0..<40 where !screen(connection).contains(marker) {
                try await Task.sleep(for: .milliseconds(50))
            }
            if screen(connection).contains(marker) { break }
        }
        #expect(screen(connection).contains(marker),
                "\(id) did not reach \(host). state=\(connection.state)\n\(screen(connection))")
        #expect(!screen(connection).contains("password:"), "\(id) asked for something on the terminal")
        if screen(connection).contains(marker), let then { try await then(connection) }
    }

    @Test func vaultPasswordOpensAnSSHSession() async throws {
        try await expectShell(on: "lab-vault", reaching: "direct")
    }

    @Test func disablingAgentForwardingDuringVaultLoginAppliesBeforeLaunch() async throws {
        let session = try #require(sessions["lab-vault"])
        var launch = try plan(session.id)
        launch.agentForwarding = .on
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain)
        defer { connection.close() }
        connection.startVault(session, plan: launch)
        launch.agentForwarding = .off
        connection.refreshSSHForwarding(from: launch)
        let deadline = Date().addingTimeInterval(15)
        while !connection.terminalView.process.running && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(connection.terminalView.process.running)
        #expect(!connection.agentForwardingRequested)
    }

    @Test func vaultCertificateOpensSSHAndSFTP() async throws {
        try await expectShell(on: "lab-vault-cert", reaching: "direct") { connection in
            let client = try #require(connection.sftp)
            let listing = try await client.list("/home/lab")
            #expect(listing.files.contains { $0.name == "whoami.txt" })
        }
    }

    fileprivate func checkVaultExpiry() async throws {
        var profile = SessionStore.oidcLab
        profile.id = UUID()
        profile.oidcRole = "termstead-expiry"
        accounts.append(VaultProfile.account)
        try #require(VaultProfile.save([profile], in: keychain))
        var session = try #require(sessions["lab-vault-cert"])
        session.vault?.profileID = profile.id
        session.vault?.signingRole = "termstead-expiry"
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain)
        defer { connection.close() }
        connection.startVault(session, plan: try plan(session.id, sessions: [session.id: session]))
        try await waitFor(seconds: 45) { connection.isLoggedIn || !connection.state.isRunning }
        try #require(connection.isLoggedIn, "First login failed: \(connection.state)")
        let expiry = try #require(await VaultOIDC.shared.expiration(for: profile))
        try #require(expiry.timeIntervalSinceNow < 10)
        connection.terminalView.send(txt: "exit\r")
        try await waitFor { !connection.state.isRunning }
        try #require(!connection.state.isRunning)
        try await Task.sleep(for: .seconds(8))
        #expect(await VaultOIDC.shared.expiration(for: profile) == nil)
        connection.restart()
        try await waitFor(seconds: 45) { connection.isLoggedIn || !connection.state.isRunning }
        try #require(connection.isLoggedIn, "Reconnect failed: \(connection.state)")
        let renewed = try #require(await VaultOIDC.shared.expiration(for: profile))
        #expect(renewed > expiry)
        await VaultOIDC.shared.signOut(profile)
    }

    @Test func vaultDesktopLogins() async throws {
        accounts.append(VaultProfile.account)
        try #require(VaultProfile.save([SessionStore.vaultLab], in: keychain))
        for id in ["lab-rdp", "lab-vnc"] {
            var session = try #require(sessions[id])
            session.vault = VaultReference(path: "secret/termstead/direct", profileID: SessionStore.vaultLab.id,
                                           usernameField: session.kind == .rdp ? "username" : nil)
            session.user = ""
            let connection = Connection(sessionID: id, title: id, address: "", keyDescription: "",
                                        keychain: keychain, kind: session.kind)
            defer { connection.close() }
            connection.startVault(session, plan: nil)
            try await waitFor(seconds: 25) {
                if let desktop = connection.desktop, desktop.certificateQuestion != nil {
                    desktop.answerCertificate(trust: true)
                }
                return connection.desktop?.phase == .showing || connection.vnc?.phase == .showing
            }
            #expect(connection.desktop?.phase == .showing || connection.vnc?.phase == .showing)
        }
    }

    @Test func vaultProfilesForJumpAndTarget() async throws {
        let first = SessionStore.vaultLab
        var second = first
        second.id = UUID()
        second.name = "Target"
        try await first.testConnection()
        accounts.append(VaultProfile.account)
        try #require(VaultProfile.save([first, second], in: keychain))
        var hosts = sessions
        for (id, profile) in [("lab-bastion", first), ("lab-app-1-jump", second)] {
            hosts[id]?.auth = .password
            hosts[id]?.vault = VaultReference(path: "secret/termstead/direct", profileID: profile.id,
                                               usernameField: "username")
            hosts[id]?.user = "old-user"
            store("stale", for: SSHLaunch.sessionPasswordAccount(id))
        }
        let chain = try plan("lab-app-1-jump", sessions: hosts)
        #expect(chain.hops.first?.vault?.profileID == first.id)
        #expect(chain.target.vault?.profileID == second.id)
        try await expectShell(on: "lab-app-1-jump", reaching: "app", customPlan: chain)
    }

    @Test func directWithAKey() async throws {
        try await expectShell(on: "lab-direct", reaching: "direct")
    }

    @Test func oneJumpNamedAfterASavedSession() async throws {
        try await expectShell(on: "lab-app-1-jump", reaching: "app")
    }

    @Test func twoJumps() async throws {
        try await expectShell(on: "lab-db-2-jumps", reaching: "db")
    }

    @Test func twoJumpsTypedOut() async throws {
        try await expectShell(on: "lab-db-2-jumps-typed", reaching: "db")
    }

    @Test func oneTimePasswordWorksWithoutSaving() async throws {
        let id = "lab-direct-password"
        try await expectShell(on: id, reaching: "direct", oneTimePassword: "lab")
        #expect(!keychain.contains(SSHLaunch.sessionPasswordAccount(id)))
    }

    @Test func passwordFromTheKeychain() async throws {
        store("lab", for: SSHLaunch.sessionPasswordAccount("lab-direct-password"))
        try await expectShell(on: "lab-direct-password", reaching: "direct")
    }

    @Test func passwordsOnTheJumpHostAndTheTarget() async throws {
        let session = sessions["lab-app-password"]!
        store("lab", for: SSHLaunch.hopPasswordAccount(session.jumps[0].id))
        store("lab", for: SSHLaunch.sessionPasswordAccount(session.id))
        try await expectShell(on: "lab-app-password", reaching: "app")
    }

    @Test func passphraseFromTheKeychain() async throws {
        store("lab", for: SSHLaunch.passphraseAccount(forKey: "~/.ssh/termstead-lab-passphrase"))
        try await expectShell(on: "lab-direct-passphrase", reaching: "direct")
    }

    // MARK: - Port forwarding

    private func tunnelsSession(_ change: (inout Session) -> Void = { _ in }) -> Session {
        var session = sessions["lab-app-tunnels"]!
        change(&session)
        return session
    }

    private static func get(_ port: UInt16) async -> String {
        (try? await exchange(port: port, sending: "GET / HTTP/1.0\r\n\r\n")) ?? ""
    }

    private func waitFor(seconds: Double = 10, _ condition: () async -> Bool) async throws {
        for _ in 0..<Int(seconds * 20) where !(await condition()) { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func tab(in store: ConnectionStore, _ session: Session) throws -> Connection {
        let connection = Connection(sessionID: session.id, title: "", address: "",
                                    keyDescription: "", keychain: keychain)
        store.add(connection)
        connection.start(try plan(session.id))
        return connection
    }

    /// Listens on 127.0.0.1 and ::1, as ssh does for "localhost". Retries
    /// while the previous test's ssh lets go of the port.
    private static func takePort(_ port: UInt16) async throws -> [Int32] {
        var sockets: [Int32] = []
        for family in [AF_INET, AF_INET6] {
            let fd = socket(family, SOCK_STREAM, 0)
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            if family == AF_INET6 {
                setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &yes, socklen_t(MemoryLayout<Int32>.size))
            }
            var bound: Int32 = -1
            for _ in 0..<100 {
                if family == AF_INET {
                    var address = sockaddr_in()
                    address.sin_family = sa_family_t(AF_INET)
                    address.sin_port = port.bigEndian
                    address.sin_addr.s_addr = inet_addr("127.0.0.1")
                    bound = withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                } else {
                    var address = sockaddr_in6()
                    address.sin6_family = sa_family_t(AF_INET6)
                    address.sin6_port = port.bigEndian
                    address.sin6_addr = in6addr_loopback
                    bound = withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                        }
                    }
                }
                if bound == 0 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(bound == 0 && listen(fd, 1) == 0, "could not take port \(port) for the test")
            sockets.append(fd)
        }
        return sockets
    }

    @discardableResult
    private func startTunnels(in store: ConnectionStore, _ session: Session) throws -> [Connection] {
        let started = store.startTunnels(for: session, plan: try plan(session.id), keychain: keychain)
        try #require(!started.isEmpty)
        return started
    }

    /// A TCP connection to 127.0.0.1:`port` that the test keeps open.
    private static func connectSocket(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
        return fd
    }

    /// Whether the other end closed `fd` within `seconds`: `false` when the
    /// wait simply ran out with the connection still open.
    private static func closedByPeer(_ fd: Int32, within seconds: Int) async -> Bool {
        await BlockingWork.wait {
            var timeout = timeval(tv_sec: seconds, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var byte: UInt8 = 0
            let count = read(fd, &byte, 1)
            return count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
        }
    }

    /// Connecting opens a shell and nothing else: port forwarding is an
    /// option of its own.
    @Test func aTabOpensNoTunnels() async throws {
        let store = ConnectionStore()
        let session = tunnelsSession()
        let terminal = try tab(in: store, session)
        defer { store.close(terminal.id) }
        try await waitFor { terminal.isLoggedIn }
        #expect(terminal.isLoggedIn)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await Self.get(28080).isEmpty, "the tab opened a tunnel")
        #expect(!store.isForwarding(session.id))
    }

    /// Start Port Forwarding: the tunnels on a connection with no shell and
    /// no tab, through a jump host; app's page, and middle's resolved from app.
    @Test func tunnelsRunWithoutATab() async throws {
        let store = ConnectionStore()
        let session = tunnelsSession()
        _ = try startTunnels(in: store, session)
        defer { store.stopTunnels(sessionID: session.id) }
        try await waitFor { await Self.get(28081).contains("Hello from middle") }
        #expect(await Self.get(28080).contains("Hello from app"))
        #expect(await Self.get(28081).contains("Hello from middle"))
        #expect(store.connections.isEmpty, "a tunnel connection became a tab")
        // One connection per tunnel: Stop must be able to end each one alone.
        #expect(store.tunnels.count == session.forwards.count)
        #expect(store.sessionsWithTunnels == [session.id])
        #expect(store.isForwarding(session.id))

        // Stop Port Forwarding ends all of it, connection included.
        store.stopTunnels(sessionID: session.id)
        #expect(!store.isForwarding(session.id))
        #expect(store.tunnels.isEmpty)
        #expect(store.sessionsWithTunnels.isEmpty)
        try await waitFor { await Self.get(28080).isEmpty }
        #expect(await Self.get(28080).isEmpty)
    }

    /// A session renamed while forwarding keeps its tunnels: they answer
    /// to the new name, and are not offered to be started again on top.
    @Test func renamingKeepsTheTunnels() async throws {
        let store = ConnectionStore()
        let session = tunnelsSession()
        let web = session.forwards[0].id
        try startTunnels(in: store, session)
        defer { store.stopTunnels(sessionID: "renamed") }
        try await waitFor { store.forwardState(web, of: session.id) == .running }

        store.renameSession(from: session.id, to: "renamed")
        #expect(!store.isForwarding(session.id))
        #expect(store.isForwarding("renamed"))
        #expect(store.forwardState(web, of: "renamed") == .running)
        #expect(store.tunnels.allSatisfy { $0.sessionID == "renamed" && $0.title.hasPrefix("renamed — ") })
        var renamed = session
        renamed.id = "renamed"
        let items = store.forwardingMenuItems(for: renamed, in: SessionStore.sample())
        #expect(items.map(\.title) == ["Stop Port Forwarding"])

        // Stopping a single tunnel and all of them goes by the new name.
        store.setForward(web, of: "renamed", running: false)
        try await waitFor { await Self.get(28080).isEmpty }
        #expect(await Self.get(28080).isEmpty)
        store.stopTunnels(sessionID: "renamed")
        #expect(store.tunnels.isEmpty)
        try await waitFor { await Self.get(28081).isEmpty }
        #expect(await Self.get(28081).isEmpty)
    }

    /// One tunnel stops and starts on the running tunnel connection; the
    /// others are untouched.
    @Test func aTunnelStopsAndStartsAgain() async throws {
        let store = ConnectionStore()
        let session = tunnelsSession()
        let web = session.forwards[0].id
        _ = try startTunnels(in: store, session)
        defer { store.stopTunnels(sessionID: session.id) }
        try await waitFor { store.forwardState(web, of: session.id) == .running }
        #expect(await Self.get(28080).contains("Hello from app"))

        store.setForward(web, of: session.id, running: false)
        #expect(store.forwardState(web, of: session.id) == .stopped)
        try await waitFor { await Self.get(28080).isEmpty }
        #expect(await Self.get(28080).isEmpty, "the stopped tunnel still answers")
        #expect(await Self.get(28081).contains("Hello from middle"), "the other tunnels must stay up")

        store.setForward(web, of: session.id, running: true)
        try await waitFor { store.forwardState(web, of: session.id) == .running }
        #expect(await Self.get(28080).contains("Hello from app"))
    }

    /// Stop ends the connections already open through the tunnel — a
    /// browser's keep-alive kept a stopped tunnel working — and leaves
    /// those through the others alone.
    @Test func stoppingATunnelDropsItsOpenConnections() async throws {
        let store = ConnectionStore()
        let session = tunnelsSession()
        let web = session.forwards[0].id, middle = session.forwards[1].id
        try startTunnels(in: store, session)
        defer { store.stopTunnels(sessionID: session.id) }
        try await waitFor {
            store.forwardState(web, of: session.id) == .running
                && store.forwardState(middle, of: session.id) == .running
        }

        let throughWeb = try Self.connectSocket(port: 28080)
        defer { close(throughWeb) }
        let throughMiddle = try Self.connectSocket(port: 28081)
        defer { close(throughMiddle) }

        store.setForward(web, of: session.id, running: false)
        #expect(await Self.closedByPeer(throughWeb, within: 3), "a connection through the stopped tunnel is still open")
        #expect(!(await Self.closedByPeer(throughMiddle, within: 1)), "a connection through another tunnel was closed")

        let request = "GET / HTTP/1.0\r\n\r\n"
        _ = request.utf8CString.withUnsafeBufferPointer { write(throughMiddle, $0.baseAddress, $0.count - 1) }
        let reply = await BlockingWork.wait {
            var buffer = [UInt8](repeating: 0, count: 4096)
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(throughMiddle, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var all: [UInt8] = []
            while true {
                let count = read(throughMiddle, &buffer, buffer.count)
                guard count > 0 else { break }
                all += buffer.prefix(count)
            }
            return String(decoding: all, as: UTF8.self)
        }
        #expect(reply.contains("Hello from middle"))
    }

    /// A port something else has is a failed tunnel with the reason, and the
    /// rest open regardless.
    @Test func aTakenPortIsReported() async throws {
        let blockers = try await Self.takePort(28080)
        defer { blockers.forEach { close($0) } }

        let store = ConnectionStore()
        let session = tunnelsSession()
        _ = try startTunnels(in: store, session)
        defer { store.stopTunnels(sessionID: session.id) }
        let web = session.forwards[0].id, middle = session.forwards[1].id
        try await waitFor {
            if case .failed = store.forwardState(web, of: session.id) { return true }
            return false
        }
        #expect(store.forwardState(web, of: session.id) == .failed("Port 28080 is already in use on this Mac."))
        #expect(store.tunnelConnection(of: session.id, forward: web) == nil,
                "a refused tunnel keeps no login open")
        try await waitFor { store.forwardState(middle, of: session.id) == .running }
        #expect(await Self.get(28081).contains("Hello from middle"))
    }

    /// The remote tunnel: a port on app that leads back to this Mac — to the
    /// local tunnel to middle, so app's `wget` goes app → Mac → bastion →
    /// middle. With the local tunnel stopped there is nothing to reach.
    @Test func aRemoteTunnelLeadsBackHere() async throws {
        let store = ConnectionStore()
        let session = tunnelsSession()
        _ = try startTunnels(in: store, session)
        defer { store.stopTunnels(sessionID: session.id) }
        let terminal = try tab(in: store, session)
        defer { store.close(terminal.id) }
        try await waitFor { store.forwardState(session.forwards[3].id, of: session.id) == .running }
        #expect(store.forwardState(session.forwards[3].id, of: session.id) == .running)
        try await waitFor { store.forwardState(session.forwards[1].id, of: session.id) == .running }
        for _ in 0..<5 where !screen(terminal).contains("Hello from middle") {
            terminal.terminalView.send(txt: "wget -qO- localhost:29000 | grep h1\r")
            try await waitFor { screen(terminal).contains("Hello from middle") }
        }
        #expect(screen(terminal).contains("Hello from middle"), "\(screen(terminal))")
    }

    /// The server drops the connection — its sshd session is killed — and
    /// the tab logs in again by itself; `exit` is left alone.
    @Test func aDroppedConnectionReconnects() async throws {
        let store = ConnectionStore()
        store.reconnectsAutomatically = true
        let connection = Connection(sessionID: "lab-direct", title: "", address: "",
                                    keyDescription: "", keychain: keychain)
        store.add(connection)
        defer { store.close(connection.id) }
        connection.start(try plan("lab-direct"))
        try await waitFor { connection.isLoggedIn }
        try await Task.sleep(for: .milliseconds(500))

        // The shell's parent is the server's session process: ssh then
        // ends with 255, as with a network gone.
        connection.terminalView.send(txt: "kill -9 $PPID\r")
        try await waitFor { !connection.state.isRunning }
        #expect(connection.state == .exited(code: 255))
        #expect(screen(connection).contains("Reconnecting in 2 s"))
        try await waitFor(seconds: 20) { connection.isLoggedIn }
        #expect(connection.isLoggedIn, "\(screen(connection))")
        #expect(connection.reconnectAttempts == 0)

        try await Task.sleep(for: .milliseconds(500))
        connection.terminalView.send(txt: "exit\r")
        try await waitFor { !connection.state.isRunning }
        try await Task.sleep(for: .seconds(3))
        #expect(!connection.state.isRunning, "exit was reconnected")
        #expect(screen(connection).contains("Press Return to reconnect"))
    }

    /// A tab's log has what the server printed, as plain lines, and the
    /// connection closing.
    @Test func aTabWritesItsLog() async throws {
        let folder = directory.appendingPathComponent("logs", isDirectory: true)
        let store = ConnectionStore()
        store.logFolder = folder
        let connection = Connection(sessionID: "lab-direct", title: "lab-direct", address: "lab@127.0.0.1",
                                    keyDescription: "", keychain: keychain)
        store.add(connection)
        defer { store.close(connection.id) }
        store.startLog(connection)
        let log = try #require(connection.log)
        connection.start(try plan("lab-direct"))
        try await waitFor { connection.isLoggedIn }
        try await Task.sleep(for: .milliseconds(500))
        connection.terminalView.send(txt: "printf '\\033[31mSB_%s\\033[0m\\n' $((6*7)); exit\r")
        try await waitFor { !connection.state.isRunning }
        connection.stopLog()
        log.drain()
        #expect(!connection.isLogging)
        let text = try String(contentsOf: log.url, encoding: .utf8)
        #expect(text.contains("  SB_42\n"), "\(text)")
        #expect(!text.contains("\u{1b}"))
        #expect(text.contains("— Connection closed (exit code 0) —"), "\(text)")
    }

    /// A tunnel named in the user's own config is not opened behind
    /// Termstead's back: it could neither show it nor stop it.
    @Test func theConfigsOwnTunnelsAreCleared() async throws {
        let store = ConnectionStore()
        let connection = Connection(sessionID: "lab-direct", title: "", address: "",
                                    keyDescription: "", keychain: keychain)
        store.add(connection)
        defer { store.close(connection.id) }
        var withTunnel = try plan("lab-direct")
        withTunnel.config = "Host *\n  LocalForward 28090 localhost:80\n\n" + withTunnel.config
        connection.start(withTunnel)
        try await waitFor { connection.isLoggedIn }
        #expect(connection.isLoggedIn)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await Self.get(28090).isEmpty, "the config's LocalForward was opened")
    }

    /// Sends `request` to 127.0.0.1:`port` and reads the reply until the
    /// server closes the connection.
    private static func exchange(port: UInt16, sending request: String) async throws -> String {
        try await BlockingWork.run {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
            _ = request.utf8CString.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count - 1) }
            var reply: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(fd, &buffer, buffer.count)
                guard count > 0 else { break }
                reply += buffer.prefix(count)
            }
            return String(decoding: reply, as: UTF8.self)
        }
    }

    // MARK: - Files (the lab seeds each home folder; see TestLab/entrypoint.sh)

    /// Both a new plan and a tab's cached reconnect plan must follow a
    /// renamed saved bastion and its moved Keychain password.
    @Test func renamingASavedBastionKeepsPasswordAuthAndSFTPOnReconnect() async throws {
        let model = SessionStore(tree: [lab.group], sessions: sessions, selectedID: nil, pinnedIDs: [])
        var bastion = try #require(model.session("lab-bastion"))
        bastion.auth = .password
        model.applySessionEdits(originalID: bastion.id, updated: bastion, parentID: nil)
        let oldAccount = SSHLaunch.sessionPasswordAccount(bastion.id)
        let newAccount = SSHLaunch.sessionPasswordAccount("renamed bastion")
        store("lab", for: oldAccount)
        accounts.append(newAccount)
        let target = try #require(model.session("lab-app-1-jump"))
        var launch = try SSHLaunch.plan(for: target, sessions: model.sessions)
        launch.config = """
        Host *
          StrictHostKeyChecking accept-new
          UserKnownHostsFile \(directory.appendingPathComponent("known_hosts").path)
          IdentityAgent none

        """ + launch.config
        let tabs = ConnectionStore()
        let connection = Connection(sessionID: target.id, title: target.id, address: "", keyDescription: "",
                                    keychain: keychain)
        tabs.add(connection)
        defer { tabs.closeAll() }
        connection.start(launch)
        try await wait(timeout: 20) { connection.isLoggedIn }

        #expect(model.renameSession(bastion.id, to: "renamed bastion"))
        tabs.renameSession(from: bastion.id, to: "renamed bastion")
        keychain.move(oldAccount, to: newAccount)
        let fresh = try SSHLaunch.plan(for: #require(model.session(target.id)), sessions: model.sessions)
        #expect(fresh.hops[0].host == bastion.host)
        #expect(fresh.hops[0].passwordAccount == newAccount)
        #expect(connection.plan?.hops[0].passwordAccount == newAccount)

        connection.terminalView.send(txt: "exit\r")
        try await wait { !connection.state.isRunning }
        connection.restart()
        try await wait(timeout: 20) { connection.isLoggedIn }
        let client = try #require(connection.sftp)
        let listing = try await client.list("/home/lab")
        #expect(listing.files.contains { $0.name == "whoami.txt" })
    }

    @Test func encryptedSessionImportConnectsWithRemappedJumpPasswordsAndSFTP() async throws {
        let model = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        var bastion = try #require(sessions["lab-bastion"])
        bastion.auth = .password
        model.createSession(bastion, parentID: nil)
        var target = try #require(sessions["lab-app-1-jump"])
        target.auth = .password
        target.forwards = []
        model.createSession(target, parentID: nil)
        for id in [bastion.id, target.id] { store("lab", for: SSHLaunch.sessionPasswordAccount(id)) }
        let snapshot = model.snapshot
        let credentials = try SessionTransfer.credentials(for: snapshot, using: keychain)
        let document = try SessionArchive.document(snapshot, credentials: credentials)
        let data = try SessionArchive.encode(document, password: "lab-backup-password")
        let archive = try SessionArchive.decode(data, password: "lab-backup-password")
        let destination = try #require(model.currentGroupID(ofSession: target.id))
        let (imported, saved) = try await SessionTransfer.importSessions(archive, into: model, conflict: .keepBoth,
            destinationGroupID: destination, keepFolders: false, keychain: keychain)
        accounts.append(contentsOf: imported.secrets.map(\.account))
        #expect(saved == 2)
        let copy = try #require(model.session("\(target.id) (2)"))
        #expect(model.currentGroupID(ofSession: copy.id) == destination)
        #expect(model.tree.count == 1)
        var launch = try SSHLaunch.plan(for: copy, sessions: model.sessions)
        #expect(launch.hops.first?.passwordAccount == SSHLaunch.sessionPasswordAccount("\(bastion.id) (2)"))
        launch.config = """
        Host *
          StrictHostKeyChecking accept-new
          UserKnownHostsFile \(directory.appendingPathComponent("known_hosts").path)
          IdentityAgent none

        """ + launch.config
        let connection = Connection(sessionID: copy.id, title: copy.id, address: "", keyDescription: "", keychain: keychain)
        defer { connection.close() }
        connection.start(launch)
        try await wait(timeout: 20) { connection.isLoggedIn }
        let listing = try await #require(connection.sftp).list("/home/lab")
        #expect(listing.files.contains { $0.name == "whoami.txt" })
    }

    @Test func repeatedEncryptedImportUsesThePreviouslyImportedAndRenamedBastion() async throws {
        let sourceSecrets = KeychainStore(service: "termstead-repeat-source-\(UUID())")
        let source = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        var bastion = try #require(sessions["lab-bastion"])
        bastion.auth = .password
        source.createSession(bastion, parentID: nil)
        let oldAccount = SSHLaunch.sessionPasswordAccount(bastion.id)
        sourceSecrets.set("lab", for: oldAccount)
        var target = try #require(sessions["lab-app-1-jump"])
        target.auth = .password
        target.forwards = []
        let targetAccount = SSHLaunch.sessionPasswordAccount(target.id)
        defer { sourceSecrets.delete(oldAccount); sourceSecrets.delete(targetAccount) }
        func archive() throws -> SessionArchive.Contents {
            let credentials = try SessionTransfer.credentials(for: source.snapshot, using: sourceSecrets)
            let document = try SessionArchive.document(source.snapshot, credentials: credentials)
            let data = try SessionArchive.encode(document, password: "repeat-import-password")
            return try SessionArchive.decode(data, password: "repeat-import-password")
        }
        let destination = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        let group = try #require(destination.createGroup(name: "Imported", parentID: nil, colorID: nil))
        let (first, firstSaved) = try await SessionTransfer.importSessions(archive(), into: destination,
            conflict: .keepBoth, destinationGroupID: group, keepFolders: false, keychain: keychain)
        accounts.append(contentsOf: first.secrets.map(\.account))
        #expect(firstSaved == 1)
        let renamed = "previously imported bastion"
        let newAccount = SSHLaunch.sessionPasswordAccount(renamed)
        accounts.append(newAccount)
        #expect(destination.renameSession(bastion.id, to: renamed))
        keychain.move(oldAccount, to: newAccount)
        source.createSession(target, parentID: nil)
        sourceSecrets.set("lab", for: targetAccount)
        let (second, secondSaved) = try await SessionTransfer.importSessions(archive(), into: destination,
            conflict: .skip, destinationGroupID: group, keepFolders: false, keychain: keychain)
        accounts.append(contentsOf: second.secrets.map(\.account))
        #expect(second.added.map(\.id) == [target.id])
        #expect(second.skipped == 1)
        #expect(secondSaved == 1)
        let imported = try #require(destination.session(target.id))
        var launch = try SSHLaunch.plan(for: imported, sessions: destination.sessions)
        #expect(launch.hops.first?.passwordAccount == newAccount)
        launch.config = """
        Host *
          StrictHostKeyChecking accept-new
          UserKnownHostsFile \(directory.appendingPathComponent("known_hosts").path)
          IdentityAgent none

        """ + launch.config
        let connection = Connection(sessionID: imported.id, title: imported.id, address: "", keyDescription: "", keychain: keychain)
        defer { connection.close() }
        connection.start(launch)
        try await wait(timeout: 20) { connection.isLoggedIn }
        let listing = try await #require(connection.sftp).list("/home/lab")
        #expect(listing.files.contains { $0.name == "whoami.txt" })
    }

    /// The Files tab two jumps deep, over the terminal's connection.
    @Test func filesThroughTwoJumps() async throws {
        try await expectShell(on: "lab-db-2-jumps", reaching: "db") { connection in
            let client = try #require(connection.sftp)
            let home = try await client.list(try await client.home())
            #expect(home.path == "/home/lab")
            let names = Set(home.files.map(\.name))
            for expected in ["whoami.txt", "logs", "file with spaces.txt", "кириллица.txt",
                             "q\"uote [1] *.txt", "link-to-logs", "read-only.txt", "locked"] {
                #expect(names.contains(expected), "missing \(expected)")
            }

            // It really is db: the seeded file says so.
            let local = self.directory.appendingPathComponent("dl", isDirectory: true)
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
            try await client.download("/home/lab/whoami.txt", recursive: false, to: local, as: "whoami.txt")
            #expect(try String(contentsOf: local.appendingPathComponent("whoami.txt"), encoding: .utf8)
                        .contains("on db"))

            // Symlinks: one to a folder, one to a file.
            #expect(await client.isDirectory("/home/lab/link-to-logs"))
            #expect(!(await client.isDirectory("/home/lab/link-to-nginx.conf")))

            // Refusals come back as readable messages.
            await #expect(throws: SFTPError.self) { try await client.list("/home/lab/locked") }
            let upload = local.appendingPathComponent("read-only.txt")
            try "overwrite".write(to: upload, atomically: true, encoding: .utf8)
            await #expect(throws: SFTPError.self) {
                try await client.replace("/home/lab/read-only.txt", with: upload)
            }

            // A round trip that leaves the home folder as it was.
            let note = local.appendingPathComponent("from termstead.txt")
            try "hello db".write(to: note, atomically: true, encoding: .utf8)
            try await client.upload(note, to: "/home/lab")
            #expect(try await client.list("/home/lab").files.contains { $0.name == "from termstead.txt" })
            try await client.removeFile("/home/lab/from termstead.txt")
        }
    }

    /// Passwords on the jump host and on the target: sftp needs neither again.
    @Test func filesWithPasswordsOnTheJumpHostAndTheTarget() async throws {
        let session = sessions["lab-app-password"]!
        store("lab", for: SSHLaunch.hopPasswordAccount(session.jumps[0].id))
        store("lab", for: SSHLaunch.sessionPasswordAccount(session.id))
        try await expectShell(on: "lab-app-password", reaching: "app") { connection in
            let client = try #require(connection.sftp)
            let listing = try await client.list("/home/lab/logs")
            let big = try #require(listing.files.first { $0.name == "big-20MB.bin" })
            #expect(big.size == Int64(20_971_520))
        }
    }

    /// `cd` in the terminal moves the SFTP panel along, two jumps deep.
    @Test func filesFollowTheTerminal() async throws {
        try await expectShell(on: "lab-db-2-jumps", reaching: "db") { connection in
            let client = try #require(connection.sftp)
            #expect(await client.terminalDirectory() == "/home/lab")

            let browser = connection.fileBrowser
            browser.followsTerminal = true
            browser.isShown = true
            browser.start()
            try await self.wait { browser.path == "/home/lab" }

            // Typed as the user would; the panel follows on Return.
            connection.terminalView.send(txt: "cd 'etc/nginx'\r")
            try await self.wait { browser.path == "/home/lab/etc/nginx" }
            #expect(browser.files.contains { $0.name == "nginx.conf" })

            // Switched off, it stays where it is.
            browser.followsTerminal = false
            connection.terminalView.send(txt: "cd /tmp\r")
            try await Task.sleep(for: .seconds(2))
            #expect(browser.path == "/home/lab/etc/nginx")
            #expect(await client.terminalDirectory() == "/tmp")
            browser.followsTerminal = true
            try await self.wait { browser.path == "/tmp" }
        }
    }

    /// The status bar's figures from a real Linux server, two jumps deep,
    /// over the terminal's own connection.
    @Test func serverLoadThroughTwoJumps() async throws {
        try await expectShell(on: "lab-db-2-jumps", reaching: "db") { connection in
            connection.watchesLoad = true
            try await self.wait { connection.serverLoad?.fileSystems.contains { $0.path == "/" } == true }
            let load = try #require(connection.serverLoad)
            #expect(load.fileSystems.first { $0.path == "/" }?.freeInodes != nil)
            #expect(load.memoryAvailable > 0)
            #expect(load.swap != nil)
            #expect(load.memoryTotal > 0 && load.memoryUsed <= load.memoryTotal)
            #expect(load.fileSystems.contains { $0.path == "/" })
            #expect(load.loadAverage.count == 3)
            #expect(load.uptime > 0)
            // The share and the rates need the second block, one interval on.
            try await self.wait(timeout: TimeInterval(ServerLoadScript.interval) * 3) {
                connection.serverLoad?.cpu != nil
            }
            #expect(connection.serverLoad?.receiveRate != nil)
            #expect(connection.serverLoad?.ioWait != nil)
            #expect((connection.serverLoad?.logicalCPUs ?? 0) > 0)
            #expect(connection.serverLoadHistory.count >= 2)
            let client = try #require(connection.sftp)
            let processes = try await client.serverProcessSummary()
            #expect(processes.contains("PID"))
            #expect(processes.split(whereSeparator: \.isNewline).count > 1)
            let network = try #require(await client.serverNetworkDetails())
            let interface = try #require(network.interfaces.first { $0.name == "eth0" })
            #expect(!interface.isDefault)
            #expect(!interface.addresses.isEmpty)
            #expect(interface.macAddress != nil)
            #expect(network.primaryInterface == interface)
            #expect(!connection.loadIsUnsupported)

            connection.watchesLoad = false
            let stopped = connection.serverLoad
            try await Task.sleep(for: .seconds(ServerLoadScript.interval + 1))
            #expect(connection.serverLoad == stopped, "the watch went on after it was stopped")
        }
    }

    private func wait(timeout: TimeInterval = 10, _ condition: () -> Bool,
                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("condition not met in \(timeout) s", sourceLocation: sourceLocation)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}


@MainActor
struct VaultExpiryTests {
    @Test(.enabled(if: TestLab.isUp && ProcessInfo.processInfo.environment["TERMSTEAD_VAULT_EXPIRY"] == "1"))
    func vaultReauthenticatesAfterExpiry() async throws {
        try await TestLabTests().checkVaultExpiry()
    }
}
