import AppKit
import Observation
import SwiftTerm

/// One tab: an ssh process in a pseudo-terminal, and the terminal view drawing it.
///
/// The view is created once and kept for the life of the tab. SwiftUI shows
/// whichever connection is active by handing this same view back, so switching
/// tabs never loses scrollback or restarts anything.
@MainActor
@Observable
final class Connection: Identifiable {
    enum State: Equatable {
        /// The ssh process is alive. That is all it means: authentication may
        /// still be in progress, and a password prompt counts as running.
        case running
        case exited(code: Int32?)
        /// ssh was never started, for example because the session's settings
        /// cannot be turned into a valid config.
        case failed(String)

        var isRunning: Bool { self == .running }
    }

    let id = UUID()
    /// The saved session this tab belongs to; `nil` for a quick connection.
    var sessionID: String?
    /// Captured at creation so reusing a deleted session's name cannot retarget this tab.
    let sessionIdentity: UUID?
    func belongs(to session: Session) -> Bool {
        if let sessionIdentity { return sessionIdentity == session.persistentID }
        return sessionID == session.id
    }
    var title: String
    /// `user@host:port`, as the status bar shows it.
    var address: String
    var keyDescription: String
    private(set) var state: State = .running
    private(set) var columns = 0
    private(set) var rows = 0
    /// This tab's own text size, from ⌘+ / ⌘−. `nil` follows Settings, so a
    /// tab that was never zoomed picks up a size changed there.
    var fontSize: Int?
    /// The pane the tab is in — see `ConnectionStore.layout`.
    var pane = 0
    /// The server's CPU, memory, disk and network for the status bar. Kept
    /// while the tab is in the background, so it shows at once on return;
    /// cleared when ssh ends.
    private(set) var serverLoad: ServerLoad?
    private(set) var serverLoadHistory: [ServerLoad.Reading] = []
    /// Set for the tab in front while Settings asks for server load — see
    /// `ConnectionStore.watchesServerLoad`. The watch itself runs only once
    /// ssh has logged in.
    var watchesLoad = false {
        didSet { if watchesLoad != oldValue { updateLoadWatch() } }
    }
    /// The server has no /proc to read; asking again would not change that.
    @ObservationIgnored private(set) var loadIsUnsupported = false
    @ObservationIgnored private var loadWatch: ServerLoadWatch?
    /// ssh has logged in to the target (see `watchForLogin`).
    private(set) var isLoggedIn = false
    /// The running shell's request, independent of edits to its reconnect plan.
    private(set) var agentForwardingRequested = false
    /// It got that far on this run, even if it has ended since.
    @ObservationIgnored private(set) var didLogIn = false

    @ObservationIgnored let terminalView: SSHTerminalView
    @ObservationIgnored private var relay: ProcessRelay?
    @ObservationIgnored private var workDirectory: URL?
    @ObservationIgnored private var sftpStageJournal: SFTPStageJournal?
    @ObservationIgnored private var askpass: AskpassServer?
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private var exitWatch: (any DispatchSourceProcess)?
    @ObservationIgnored private var loginWatch: (any DispatchSourceFileSystemObject)?
    /// Called each time ssh has logged in to the target — see `watchForLogin`.
    @ObservationIgnored var onLogin: (@MainActor () -> Void)?
    /// What the tab last connected with. A tunnel-only connection's
    /// tunnels are opened from it (`ConnectionStore.openForwards`).
    @ObservationIgnored private(set) var plan: SSHLaunchPlan?
    /// ssh with `-N`: the session's tunnels and no shell — the only kind of
    /// connection that opens them ("Start Port Forwarding"). Kept out of the
    /// tab strip (`ConnectionStore.tunnels`) unless it needs the user.
    let isTunnelOnly: Bool
    /// The Mac's own shell, not a server: no ssh, no Files tab, no server
    /// load, and Return after `exit` starts the shell again.
    let isLocalShell: Bool
    /// SSH, or a remote desktop. An RDP tab still has its terminal: it
    /// shows how connecting went until the desktop is up, and why it ended.
    let kind: SessionKind
    /// The remote desktop, for an RDP tab.
    let desktop: RDPDesktop?
    let vnc: VNCDesktop?
    /// File access for a VNC desktop is a separate SSH connection. It has no
    /// terminal tab and does not share the VNC server's credentials.
    private(set) var fileAccess: Connection?
    @ObservationIgnored private var fileAccessPlan: SSHLaunchPlan?
    private(set) var fileAccessTitle: String?
    private(set) var fileAccessProblem: String?
    @ObservationIgnored private var vncLaunch: VNCLaunch?
    /// What the RDP tab connected with, to reconnect with on Return.
    @ObservationIgnored private var desktopLaunch: RDPLaunch?
    /// The ssh that carries it through its jump hosts; `nil` for a desktop
    /// reached directly.
    @ObservationIgnored private var desktopTunnel: SSHLaunchPlan?
    /// Why the desktop ended, while the tunnel's ssh is being stopped: its
    /// exit then reports this rather than an exit code.
    @ObservationIgnored private var desktopEndReason: String?
    @ObservationIgnored private var didClose = false

    /// The file this tab's output is written to, while it is.
    private(set) var log: SessionLog?
    var isLogging: Bool { log != nil }
    /// The last log, to show in Finder after it was stopped.
    @ObservationIgnored private(set) var lastLogURL: URL?

    /// Settings ▸ "Reconnect when the connection drops", set by the store.
    @ObservationIgnored var reconnectsAutomatically = false
    /// The reconnect waiting to happen, and how many came before it since
    /// the tab was last logged in.
    @ObservationIgnored private var reconnect: Task<Void, Never>?
    @ObservationIgnored private(set) var reconnectAttempts = 0

    /// Seconds before each attempt in a row; the last one repeats.
    nonisolated static let reconnectDelays = [2, 5, 10, 30, 60]
    /// About ten minutes of a server that does not answer. Time without a
    /// network does not count: nothing is tried meanwhile.
    nonisolated static let maxReconnectAttempts = 12

    /// ssh ended on its own after it was in — 255 is ssh's code for a lost
    /// or refused connection; a shell's `exit` gives the shell's code — or
    /// an attempt to get back in failed again. Never a login that never
    /// worked from the start: a wrong password would be tried for ever.
    nonisolated static func shouldReconnect(exitCode: Int32?, didLogIn: Bool, attempts: Int,
                                            isLocalShell: Bool, isTunnelOnly: Bool, isDesktopOrTelnet: Bool) -> Bool {
        guard !isLocalShell, !isTunnelOnly, !isDesktopOrTelnet, exitCode == 255 else { return false }
        return didLogIn || (attempts > 0 && attempts < maxReconnectAttempts)
    }

    /// Told when ssh ends, before the tab is closed or reconnected.
    @ObservationIgnored var onEnded: (() -> Void)?

    init(sessionID: String?, title: String, address: String, keyDescription: String,
         keychain: KeychainStore = .shared, isTunnelOnly: Bool = false, kind: SessionKind = .ssh,
         isLocalShell: Bool = false, sessionIdentity: UUID? = nil) {
        self.sessionIdentity = sessionIdentity
        self.keychain = keychain
        self.isTunnelOnly = isTunnelOnly
        self.isLocalShell = isLocalShell
        self.kind = kind
        desktop = kind == .rdp ? RDPDesktop() : nil
        vnc = kind == .vnc ? VNCDesktop() : nil
        self.sessionID = sessionID
        self.title = title
        self.address = address
        self.keyDescription = keyDescription
        terminalView = SSHTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        terminalView.optionAsMetaKey = true
        let relay = ProcessRelay(owner: self)
        self.relay = relay
        terminalView.processDelegate = relay
        terminalView.onInputWhileStopped = { [weak self] data in
            // Return on a closed tab reconnects, as the closing line says.
            if data.contains(13) { self?.restart() }
        }
        terminalView.onReturnWhileRunning = { [weak self] in
            // A `cd` takes effect on Return; the Files tab may want to follow.
            self?.browser?.terminalMayHaveMoved()
        }
        terminalView.onUserInput = { [weak self] data in self?.onInput?(data) }
        terminalView.onUserPaste = { [weak self] text in self?.onPaste?(text) }
        terminalView.onOutput = { [weak self] data in self?.log?.append(Array(data)) }
        desktop?.log = { [weak self] line in
            self?.terminalView.feed(text: "\u{1b}[2m\(line)\u{1b}[0m\r\n")
        }
        desktop?.onEnded = { [weak self] reason in self?.desktopEnded(reason) }
        vnc?.log = { [weak self] line in self?.terminalView.feed(text: "\u{1b}[2m\(line)\u{1b}[0m\r\n") }
        vnc?.onEnded = { [weak self] reason in self?.desktopEnded(reason) }
        vnc?.onStableDisconnect = { [weak self] in self?.reconnectAttempts = 0 }
        vnc?.onConnected = { [weak self] in self?.startFileAccess() }
        desktop?.availableSize = { [weak self] in
            // The pane holding the terminal, while the desktop is not up.
            guard let pane = self?.terminalView.superview ?? self?.desktop?.view.superview,
                  pane.bounds.width > 0, pane.bounds.height > 0 else { return nil }
            return (pane.bounds.size, pane.window?.backingScaleFactor ?? 1)
        }
    }

    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var vaultSession: Session?

    func startVault(_ session: Session, plan: SSHLaunchPlan?) {
        guard let reference = session.vault, !didClose else { return }
        vaultSession = session
        self.plan = plan
        if !session.kind.usesSSHAuthentication { desktopTunnel = plan }
        if session.kind.usesSSHAuthentication, let plan {
            guard plan.target.vault == reference else {
                fail(VaultProfile.Failure.configuration.localizedDescription)
                return
            }
            start(plan)
            return
        }
        state = .running
        preparationTask?.cancel()
        preparationTask = Task { [weak self, keychain] in
            do {
                guard session.auth == .password else { throw VaultProfile.Failure.configuration }
                let values = try await VaultProfile.resolve(reference, keychain: keychain,
                                                            lab: SessionStore.labVaultProfile(for: session))
                var session = session
                session.user = values.username ?? session.user
                guard let self, !Task.isCancelled, !didClose else { return }
                preparationTask = nil
                switch session.kind {
                case .rdp:
                    var launch = RDPLaunch(session: session, password: values.password)
                    launch.passwordAccount = nil
                    start(launch, tunnel: plan)
                case .vnc:
                    vnc?.refreshLogin = {
                        try await VaultProfile.resolve(reference, keychain: keychain,
                                                       lab: SessionStore.labVaultProfile(for: session))
                    }
                    var launch = VNCLaunch(session: session, password: values.password)
                    launch.passwordAccount = nil
                    start(launch, tunnel: plan)
                default: throw VaultProfile.Failure.configuration
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                preparationTask = nil
                fail(error.localizedDescription)
                onEnded?()
            }
        }
    }

    /// Opens the remote desktop: straight to the server, or through the jump
    /// hosts. Then ssh runs in the terminal first — host keys, passwords and
    /// errors as in any tab — and once it has logged in to the last hop the
    /// desktop is forwarded to a Unix socket in the private work folder.
    func start(_ launch: RDPLaunch, tunnel: SSHLaunchPlan? = nil) {
        guard !didClose, let desktop else { return }
        desktopLaunch = launch
        desktopTunnel = tunnel
        desktopEndReason = nil
        guard let tunnel else {
            state = .running
            desktop.start(launch) {
                try await RDPSocket.connect(host: launch.host, port: launch.port)
            }
            return
        }
        let route = (tunnel.hops + [tunnel.target]).map(\.host).joined(separator: " → ")
        terminalView.feed(text: "\u{1b}[2mOpening a tunnel through \(route)…\u{1b}[0m\r\n")
        start(tunnel)
    }

    /// The tunnel is logged in: the desktop goes through it.
    private func openDesktopThroughTunnel() {
        if let vnc, let launch = vncLaunch, let workDirectory {
            let socket = workDirectory.appendingPathComponent("vnc").path
            vnc.start(launch) { [weak self] in
                guard let self else { throw RDPSocket.Failure.connect("the tab closed") }
                if !FileManager.default.fileExists(atPath: socket) {
                    let arguments = try SSHLaunch.socketForwardArguments(socket: socket, host: launch.host, port: launch.port)
                    if let problem = await forward(arguments) {
                        throw RDPSocket.Failure.connect(ConnectionStore.lastLine(problem))
                    }
                }
                return try RDPSocket.connect(unixPath: socket)
            }
            return
        }
        guard let desktop, let launch = desktopLaunch, let workDirectory else { return }
        let socket = workDirectory.appendingPathComponent("rdp").path
        desktop.start(launch) { [weak self] in
            guard let self else { throw RDPSocket.Failure.connect("the tab closed") }
            // Once per tunnel; a login tried again reuses it.
            if !FileManager.default.fileExists(atPath: socket) {
                let arguments = try SSHLaunch.socketForwardArguments(socket: socket, host: launch.host,
                                                                  port: launch.port)
                if let problem = await forward(arguments) {
                    throw RDPSocket.Failure.connect(ConnectionStore.lastLine(problem))
                }
            }
            return try RDPSocket.connect(unixPath: socket)
        }
    }

    func start(_ launch: VNCLaunch, tunnel: SSHLaunchPlan? = nil) {
        guard !didClose, let vnc else { return }
        vncLaunch = launch
        desktopTunnel = tunnel
        desktopEndReason = nil
        state = .running
        if let tunnel {
            let route = (tunnel.hops + [tunnel.target]).map(\.host).joined(separator: " → ")
            terminalView.feed(text: "\u{1b}[2mOpening a tunnel through \(route)…\u{1b}[0m\r\n")
            start(tunnel)
        } else {
            vnc.start(launch) {
                try await RDPSocket.connect(host: launch.host, port: launch.port, responsiveKeepalive: true)
            }
        }
    }

    /// The tunnel is logged in: `termstead-telnet` is waiting for this socket.
    private func openTelnetThroughTunnel() {
        guard let telnetTarget, let workDirectory else { return }
        let socket = workDirectory.appendingPathComponent(Self.telnetSocket).path
        Task { [weak self] in
            guard let self else { return }
            var problem: String?
            do {
                let arguments = try SSHLaunch.socketForwardArguments(socket: socket, host: telnetTarget.host,
                                                                     port: telnetTarget.port)
                problem = await forward(arguments)
            } catch {
                problem = String(describing: error)
            }
            guard let problem, state.isRunning else { return }
            terminalView.feed(text: "\u{1b}[31mCould not open the tunnel: \(ConnectionStore.lastLine(problem))\u{1b}[0m\r\n")
            terminalView.terminate()
        }
    }

    private func forward(_ arguments: [String]) async -> String? {
        await withCheckedContinuation { continuation in
            multiplex("forward", arguments) { problem in continuation.resume(returning: problem) }
        }
    }

    private func desktopEnded(_ reason: String) {
        guard state.isRunning else { return }
        if kind == .vnc { stopFileAccess() }
        if desktopTunnel != nil, terminalView.process.running {
            // The tunnel's exit finishes the job, with this as its reason.
            desktopEndReason = reason
            terminalView.terminate()
            return
        }
        state = .exited(code: nil)
        onEnded?()
        terminalView.feed(text: "\r\n\u{1b}[2m\(reason) Press Return to reconnect.\u{1b}[0m\r\n")
    }

    /// Keystrokes and snippets to forward to the other panes.
    @ObservationIgnored var onInput: ((ArraySlice<UInt8>) -> Void)?
    @ObservationIgnored var onPaste: ((String) -> Void)?

    /// Starts ssh with `plan`, or restarts it after it exited.
    func start(_ plan: SSHLaunchPlan, oneTimePassword: String? = nil) {
        guard !didClose else { return }
        self.plan = plan
        // Keep one-time input out of the saved plan and subsequent retries.
        let supplied: [String: String]
        if let oneTimePassword, plan.target.auth == .password, plan.target.vault == nil,
           let account = plan.target.passwordAccount {
            supplied = [account: oneTimePassword]
        } else {
            supplied = [:]
        }
        let endpoints = plan.hops + [plan.target]
        preparationTask?.cancel()
        guard endpoints.contains(where: { $0.vault != nil }) else {
            launchSSH(plan, passwords: supplied)
            return
        }
        state = .running
        let lab = vaultSession.flatMap(SessionStore.labVaultProfile)
        preparationTask = Task { [weak self, keychain] in
            do {
                var resolved = plan
                var certificates: [String: String] = [:]
                var passwords = supplied
                for (index, endpoint) in endpoints.enumerated() {
                    guard let reference = endpoint.vault else { continue }
                    let keyPath: String?
                    if case .key(let path) = endpoint.auth { keyPath = path } else { keyPath = nil }
                    guard reference.signsKey ? keyPath != nil : endpoint.auth == .password else {
                        throw VaultProfile.Failure.configuration
                    }
                    let values = try await VaultProfile.resolve(reference, keychain: keychain,
                        lab: index == plan.hops.count ? lab : nil, keyPath: keyPath, user: endpoint.user)
                    if let certificate = values.certificate {
                        certificates[endpoint.alias] = certificate
                    } else {
                        guard let account = endpoint.passwordAccount else { throw VaultProfile.Failure.configuration }
                        passwords[account] = values.password
                    }
                    if let user = values.username {
                        try SSHLaunch.validate(user, field: "Vault username")
                        if index == plan.hops.count { resolved.target.user = user }
                        else { resolved.hops[index].user = user }
                    }
                    try Task.checkCancellation()
                }
                guard let self, !didClose else { return }
                preparationTask = nil
                // Session settings may have changed while Vault was resolving credentials.
                resolved.agentForwarding = self.plan?.agentForwarding ?? .off
                launchSSH(resolved, passwords: passwords, certificates: certificates)
            } catch {
                guard let self, !Task.isCancelled else { return }
                preparationTask = nil
                fail(error.localizedDescription)
                onEnded?()
            }
        }
    }

    private func launchSSH(_ plan: SSHLaunchPlan, passwords: [String: String], certificates: [String: String] = [:]) {
        agentForwardingRequested = kind == .ssh && !isTunnelOnly && plan.agentForwarding == .on
        isLoggedIn = false
        didLogIn = false
        stopLoadWatch()
        serverLoad = nil
        serverLoadHistory.removeAll()
        removeWorkDirectory()

        do {
            let directory = try Self.makeWorkDirectory()
            workDirectory = directory
            let configURL = directory.appendingPathComponent("ssh_config")
            var config = plan.config
            for (index, endpoint) in (plan.hops + [plan.target]).enumerated() where endpoint.vault != nil {
                let header = "Host \(endpoint.alias)\n"
                guard let range = config.range(of: header) else { throw VaultProfile.Failure.configuration }
                var options = ""
                if endpoint.vault?.usernameField != nil, let user = endpoint.user {
                    options += "  User \(user)\n"
                }
                if let certificate = certificates[endpoint.alias] {
                    let file = directory.appendingPathComponent("cert-\(index).pub")
                    try Self.writePrivate(certificate, to: file)
                    options += "  CertificateFile \"\(file.path)\"\n  PreferredAuthentications publickey\n"
                }
                config.insert(contentsOf: options, at: range.upperBound)
            }
            try Self.writePrivate(plan.launchConfig(base: config), to: configURL)
            // Exclude runtime options so the journal still finds earlier uploads.
            sftpStageJournal = SFTPStageJournal(config: config)

            // The helper is only brought in when there is something stored to
            // give it; otherwise ssh prompts exactly as it always would.
            var extra: [String: String] = [:]
            if !passwords.isEmpty || AskpassServer.hasStoredSecrets(for: plan, keychain: keychain) {
                guard let server = AskpassServer(directory: directory, matcher: AskpassMatcher(plan: plan),
                                                 keychain: keychain, suppliedPasswords: passwords) else {
                    throw VaultProfile.Failure.configuration
                }
                askpass = server
                extra = server.environment
            }

            state = .running
            let control = directory.appendingPathComponent("cm").path
            let arguments = plan.arguments(configPath: configURL.path, controlPath: control,
                                           tunnelOnly: isTunnelOnly || kind != .ssh)
            if let telnetTarget {
                // Telnet has the terminal in the end, so it is the tab's
                // process, and ssh its child until then and after.
                terminalView.startProcess(executable: Self.telnetExecutable,
                                          args: ["--line-ending", telnetTarget.lineEnding.rawValue,
                                                 "--via", directory.appendingPathComponent(Self.telnetSocket).path,
                                                 telnetTarget.host, String(telnetTarget.port),
                                                 SSHLaunch.executable] + arguments,
                                          environment: Self.environment(extra: extra),
                                          execName: "termstead-telnet",
                                          currentDirectory: NSHomeDirectory())
            } else {
                terminalView.startProcess(executable: SSHLaunch.executable, args: arguments,
                                          environment: Self.environment(extra: extra),
                                          execName: "ssh")
            }
            watchForExit(of: terminalView.process.shellPid)
            watchForLogin(controlPath: control, in: directory)
        } catch {
            fail("Could not prepare the connection: \(error.localizedDescription)")
        }
    }

    /// How the Files panel reaches this tab's server: `sftp` over the
    /// terminal's own connection. `nil` while ssh is not running.
    var sftp: SFTPClient? {
        guard state.isRunning, let workDirectory, let plan else { return nil }
        if kind == .sftp, !isLoggedIn { return nil }
        return SFTPClient(configPath: workDirectory.appendingPathComponent("ssh_config").path,
                          controlPath: workDirectory.appendingPathComponent("cm").path,
                          alias: plan.target.alias, usesOnlySFTP: kind == .sftp, stageJournal: sftpStageJournal,
                          requiresMaster: true)
    }

    /// What the Files panel browses: the server over SFTP, or this Mac for
    /// a local terminal.
    var files: (any FileSource)? {
        if kind == .s3 { return s3Client }
        if kind == .vnc { return fileAccess?.sftp }
        if isLocalShell {
            guard state.isRunning else { return nil }
            return LocalFiles(shellPID: terminalView.process.shellPid, terminalFD: terminalView.process.childfd)
        }
        return sftp
    }

    @ObservationIgnored private var s3Client: S3Client?
    @ObservationIgnored private var s3Login: Task<Void, Never>?
    @ObservationIgnored private var s3Session: Session?

    private(set) var waitingForS3Jump = false
    @ObservationIgnored private var s3Tunnel: SSHLaunchPlan?
    @ObservationIgnored private var s3Forwards: [String: Task<String, any Error>] = [:]
    @ObservationIgnored private var s3Failure: String?

    func startS3(_ session: Session, tunnel: SSHLaunchPlan? = nil) {
        guard !didClose else { return }
        guard session.jumps.isEmpty || tunnel != nil else { return fail("Missing SSH route for S3.") }
        s3Session = session
        s3Tunnel = tunnel
        s3Failure = nil
        s3Login?.cancel()
        s3Client = nil
        if let tunnel {
            waitingForS3Jump = true
            terminalView.feed(text: "Opening an SSH tunnel to S3…\r\n")
            start(tunnel)
            if !state.isRunning { waitingForS3Jump = false }
        } else {
            connectS3(session)
        }
    }

    /// One private Unix socket per S3 authority. Concurrent listings and file
    /// transfers share the same pending forward, never an exposed TCP port.
    private func s3Socket(host: String, port: Int, directory: URL) async throws -> String {
        guard !didClose, state.isRunning, workDirectory == directory else { throw SFTPError.notReady }
        let key = "\(host):\(port)"
        if let pending = s3Forwards[key] { return try await pending.value }
        let socket = directory.appendingPathComponent("s3-" + String(s3Forwards.count) + "-" + UUID().uuidString.prefix(6)).path
        let args = try SSHLaunch.socketForwardArguments(socket: socket, host: host, port: port)
        let task = Task { [weak self] in
            guard let self, workDirectory == directory else { throw SFTPError.notReady }
            if let error = await forward(args) { throw SFTPError.failed(ConnectionStore.lastLine(error)) }
            guard workDirectory == directory, !didClose else { throw SFTPError.notReady }
            return socket
        }
        s3Forwards[key] = task
        do { return try await task.value }
        catch {
            if workDirectory == directory { s3Forwards[key] = nil }
            throw error
        }
    }

    private func s3Failed(_ message: String) {
        if s3Tunnel != nil, terminalView.process.running {
            s3Failure = message
            terminalView.terminate()
        } else {
            state = .failed(message)
        }
    }

    private func connectS3(_ session: Session) {
        guard !didClose else { return }
        guard let identity = session.persistentID else {
            s3Failed("Save the S3 session before connecting.")
            return
        }
        let route: S3Transport.Route?
        if s3Tunnel != nil {
            guard let directory = workDirectory else { return s3Failed("Missing SSH tunnel.") }
            route = { [weak self] host, port in
                guard let self else { throw SFTPError.notReady }
                return try await self.s3Socket(host: host, port: port, directory: directory)
            }
        } else { route = nil }
        state = .running
        isLoggedIn = false
        let browser = fileBrowser
        let labSecret = SessionStore.s3LabSecret(for: session)
        s3Login = Task { [weak self, keychain] in
            do {
                let client = try await BlockingWork.run {
                    let options = session.s3Options ?? S3Options()
                    let signer = try S3Signer(endpoint: session.host, options: options,
                                              accessKey: session.user,
                                              secret: options.isAnonymous ? "" : (labSecret ?? keychain.secret(for: S3Options.secretAccount(identity)) ?? ""),
                                              token: !options.isAnonymous && labSecret == nil ? keychain.secret(for: S3Options.tokenAccount(identity)) ?? "" : "")
                    return S3Client(signer: signer, route: route, jumps: session.jumps)
                }
                guard !Task.isCancelled else { return }
                self?.s3Client = client
                let ready = await browser.loadAfterLogin()
                guard let self, !Task.isCancelled else { return }
                guard ready else {
                    s3Failed(browser.problem ?? "Unable to open the S3 bucket.")
                    return
                }
                isLoggedIn = true
                didLogIn = true
                browser.sourceReady()
                onLogin?()
            } catch {
                if !Task.isCancelled { self?.s3Failed((error as? SFTPError)?.description ?? error.localizedDescription) }
            }
        }
    }

    func configureFileAccess(_ plan: SSHLaunchPlan?, title: String? = nil, problem: String? = nil) {
        if fileAccessPlan != plan { browser?.sourceChanged() }
        fileAccess?.close()
        fileAccess = nil
        fileAccessPlan = plan
        fileAccessTitle = title
        fileAccessProblem = problem
        if vnc?.phase == .showing { startFileAccess() }
        browser?.resetForNewSource()
    }

    private func startFileAccess() {
        guard kind == .vnc, vnc?.phase == .showing, let plan = fileAccessPlan,
              fileAccess?.state.isRunning != true else { return }
        fileAccess?.close()
        let title = fileAccessTitle ?? self.title
        let access = Connection(sessionID: nil, title: title, address: plan.target.host,
                                keyDescription: "SFTP", isTunnelOnly: true)
        fileAccess = access
        fileAccessProblem = nil
        access.onLogin = { [weak self, weak access] in
            guard let self, self.fileAccess === access else { return }
            self.browser?.sourceReady()
            if self.browser?.isShown == true { self.browser?.refresh() }
            self.onLogin?()
        }
        access.onEnded = { [weak self, weak access] in
            guard let self, self.fileAccess === access else { return }
            self.fileAccessProblem = "SSH file access disconnected. Reconnect file access to try again."
            self.browser?.transfers.sourceDisconnected()
            if self.browser?.isShown == true { self.browser?.refresh() }
        }
        access.start(plan)
        if case .failed(let message) = access.state { fileAccessProblem = message }
    }

    private func stopFileAccess() {
        fileAccess?.onEnded = nil
        fileAccess?.close()
        fileAccess = nil
        if browser?.isShown == true { browser?.refresh() }
    }

    func reconnectFileAccess() {
        guard vnc?.phase == .showing, fileAccessPlan != nil else { return }
        stopFileAccess()
        startFileAccess()
        browser?.resetForNewSource()
    }

    /// The tab's file browser, made the first time the Files panel shows it.
    @ObservationIgnored private var browser: FileBrowser?
    var preservesSidebarOnLogin = false
    var hasFileConflict = false
    var initialFileDirectory: String?
    var rememberedFileDirectory: String? { browser?.path ?? initialFileDirectory }

    var fileBrowser: FileBrowser {
        if let browser { return browser }
        let made = FileBrowser(connection: self)
        browser = made
        return made
    }

    func stopFileBrowser() {
        browser?.stop()
    }

    private(set) var kubernetes: KubernetesBrowser?
    @ObservationIgnored private(set) var kubernetesShell: KubernetesCommand?
    @ObservationIgnored var kubernetesParentID: UUID?

    func startKubernetes(lab: String?, config: String? = nil) {
        let browser = KubernetesBrowser()
        kubernetes = browser
        guard let sessionIdentity else { return }
        let account = SessionKind.kubeconfigAccount(sessionIdentity)
        browser.open(account: account, keychain: keychain, lab: lab, config: config)
    }

    func startKubernetesShell(_ command: KubernetesCommand) {
        guard !didClose else { return }
        if kubernetesShell == nil {
            guard command.openShellTab() else { return fail("The Kubernetes session has closed.") }
            kubernetesShell = command
        }
        reconnectsAutomatically = false
        state = .running
        preparationTask?.cancel()
        preparationTask = Task { [weak self] in
            do {
                try await command.verifyTarget()
                guard let self, !Task.isCancelled, !didClose else { return }
                preparationTask = nil
                launchKubernetesShell(command)
            } catch {
                guard let self, !Task.isCancelled, !didClose else { return }
                preparationTask = nil
                fail(error.localizedDescription)
            }
        }
    }

    private func launchKubernetesShell(_ command: KubernetesCommand) {
        let environment = command.environment.map { "\($0.key)=\($0.value)" }
        terminalView.startProcess(executable: command.executable, args: command.arguments,
                                  environment: environment, execName: URL(fileURLWithPath: command.executable).lastPathComponent)
        watchForExit(of: terminalView.process.shellPid)
    }

    /// The user's login shell, in their home folder, as Terminal starts it:
    /// a leading "-" in its name makes it a login shell, which reads the
    /// profile — the app's own environment, from Finder, has no `PATH` of
    /// the user's.
    func startLocalShell() {
        guard !didClose, isLocalShell else { return }
        let shell = Self.loginShell
        state = .running
        terminalView.startProcess(executable: shell, args: [], environment: Self.environment(extra: [:]),
                                  execName: "-" + (shell as NSString).lastPathComponent,
                                  currentDirectory: NSHomeDirectory())
        watchForExit(of: terminalView.process.shellPid)
        // Nothing to log in to: the shell's start is its login, and the
        // sidebar turns to this Mac's files as it does to a server's.
        onLogin?()
    }

    @ObservationIgnored private var serialSession: Session?

    func sendSerialBreak() {
        let pid = terminalView.process.shellPid
        guard kind == .serial, state.isRunning, pid > 0 else { return }
        if kill(pid, SIGUSR1) != 0 { terminalView.feed(text: "\r\nSerial: Break failed.\r\n") }
    }

    func startSerial(_ session: Session) {
        guard !didClose else { return }
        serialSession = session
        guard let data = try? JSONEncoder().encode(session.serialOptions ?? SerialOptions()) else {
            fail("Invalid serial settings.")
            return
        }
        state = .running
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/termstead-serial")
        terminalView.startProcess(executable: executable.path,
                                  args: [session.host, String(decoding: data, as: UTF8.self)],
                                  environment: Self.environment(extra: [:]), execName: "termstead-serial",
                                  currentDirectory: NSHomeDirectory())
        watchForExit(of: terminalView.process.shellPid)
    }

    /// Where a Telnet tab connects, to connect again on Return.
    @ObservationIgnored private var telnetTarget: (host: String, port: Int, lineEnding: TelnetLineEnding,
                                                   tunnel: SSHLaunchPlan?)?
    /// Where a Telnet tab's tunnel comes out, in its work folder.
    nonisolated private static let telnetSocket = "telnet"

    /// `termstead-telnet`, beside the app's executable, in the terminal as
    /// ssh would be: there is no login to watch for, and the server asks
    /// for user and password on screen. With a `tunnel` ssh logs in to the
    /// jump hosts first, on the same terminal.
    func startTelnet(host: String, port: Int, lineEnding: TelnetLineEnding = .crlf, tunnel: SSHLaunchPlan? = nil) {
        guard !didClose else { return }
        telnetTarget = (host, port, lineEnding, tunnel)
        if let tunnel {
            let route = (tunnel.hops + [tunnel.target]).map(\.host).joined(separator: " → ")
            terminalView.feed(text: "\u{1b}[2mOpening a tunnel through \(route)…\u{1b}[0m\r\n")
            start(tunnel)
            return
        }
        state = .running
        terminalView.startProcess(executable: Self.telnetExecutable,
                                  args: ["--line-ending", lineEnding.rawValue, host, String(port)],
                                  environment: Self.environment(extra: [:]), execName: "termstead-telnet",
                                  currentDirectory: NSHomeDirectory())
        watchForExit(of: terminalView.process.shellPid)
    }

    static var telnetExecutable: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/termstead-telnet").path
    }

    /// The shell the user's account names, as `chsh` set it.
    nonisolated static var loginShell: String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return "/bin/zsh"
    }

    func restart(automatically: Bool = false) {
        reconnect?.cancel()
        reconnect = nil
        if let kubernetesShell {
            if !state.isRunning { startKubernetesShell(kubernetesShell) }
            return
        }
        if let serialSession {
            guard !state.isRunning else { return }
            terminalView.feed(text: "\r\n")
            startSerial(serialSession)
            return
        }
        if let vaultSession, !state.isRunning {
            if !automatically { reconnectAttempts = 0 }
            startVault(vaultSession, plan: vaultSession.kind.usesSSHAuthentication ? plan : desktopTunnel)
            return
        }
        if let s3Session, !state.isRunning { startS3(s3Session, tunnel: s3Tunnel); return }
        if let vncLaunch, !state.isRunning {
            if !automatically { reconnectAttempts = 0 }
            terminalView.feed(text: "\r\n")
            start(vnc?.lastLaunch ?? vncLaunch, tunnel: desktopTunnel)
            return
        }
        if let telnetTarget {
            guard !state.isRunning else { return }
            terminalView.feed(text: "\r\n")
            startTelnet(host: telnetTarget.host, port: telnetTarget.port,
                        lineEnding: telnetTarget.lineEnding, tunnel: telnetTarget.tunnel)
            return
        }
        if isLocalShell {
            guard !state.isRunning else { return }
            terminalView.feed(text: "\r\n")
            startLocalShell()
            return
        }
        if let desktopLaunch, !state.isRunning {
            terminalView.feed(text: "\r\n")
            // As it last logged in: a login typed into the tab included.
            start(desktop?.lastLaunch ?? desktopLaunch, tunnel: desktopTunnel)
            return
        }
        guard let plan, !state.isRunning else { return }
        // The old output stays above, the way a terminal keeps a finished
        // command's: it is often what the user needs to read.
        terminalView.feed(text: "\r\n")
        start(plan)
    }

    private func matchesSSHRoute(_ other: SSHLaunchPlan?) -> Bool {
        guard let plan, let other else { return false }
        return plan.target == other.target && plan.hops == other.hops
    }

    /// Keep the running shell and its cached route. Never grant that old
    /// route access meant for a different server on the next reconnect.
    func refreshSSHForwarding(from saved: SSHLaunchPlan?) {
        let permitted = matchesSSHRoute(saved) ? saved : nil
        plan?.agentForwarding = permitted?.agentForwarding ?? .off
    }

    func renameSessionAccount(from oldID: String, to newID: String) {
        vaultSession?.id = newID
        plan?.renameSessionAccount(from: oldID, to: newID)
        s3Tunnel?.renameSessionAccount(from: oldID, to: newID)
        desktopTunnel?.renameSessionAccount(from: oldID, to: newID)
        let oldAccount = SSHLaunch.sessionPasswordAccount(oldID)
        let newAccount = SSHLaunch.sessionPasswordAccount(newID)
        if vncLaunch?.passwordAccount == oldAccount { vncLaunch?.passwordAccount = newAccount }
        vnc?.renameAccount(from: oldAccount, to: newAccount)
        vnc?.renameFilesSSHAccount(from: oldID, to: newID)
        fileAccessPlan?.renameSessionAccount(from: oldID, to: newID)
        fileAccess?.renameSessionAccount(from: oldID, to: newID)
        if var target = telnetTarget {
            target.tunnel?.renameSessionAccount(from: oldID, to: newID)
            telnetTarget = target
        }
    }

    /// Ends the process and cleans up; the tab is going away.
    func close() {
        didClose = true
        kubernetes?.close()
        kubernetes = nil
        preparationTask?.cancel()
        s3Login?.cancel()
        reconnect?.cancel()
        stopLog()
        stopLoadWatch()
        stopFileBrowser()
        s3Client = nil
        stopFileAccess()
        // SwiftTerm stops watching the process the moment `terminate` signals
        // it, and the tab's own watch goes here: without this nobody called
        // `waitpid`, and each closed tab left a zombie until Termstead quit.
        let watchedPID = exitWatch == nil ? nil : terminalView.process.shellPid
        exitWatch?.cancel()
        exitWatch = nil
        desktop?.stop()
        vnc?.stop()
        if state.isRunning, terminalView.process.running { terminalView.terminate() }
        if let watchedPID {
            // kubectl exec handles SIGTERM itself. If still our live child,
            // stop it before handing reaping to the background queue.
            if kubernetesShell != nil, watchedPID > 0, waitpid(watchedPID, nil, WNOHANG) == 0 {
                Darwin.kill(watchedPID, SIGKILL)
            }
            ProcessReaper.shared.collect(watchedPID)
        }
        kubernetesShell?.closeShellTab()
        kubernetesShell = nil
        removeWorkDirectory()
    }

    func fail(_ message: String) {
        state = .failed(message)
        terminalView.feed(text: "\r\n\u{1b}[31m\(message)\u{1b}[0m\r\n")
    }

    /// SwiftTerm 1.11 cannot be relied on to say that ssh ended: when the
    /// terminal reaches end-of-file before its exit monitor fires, it cancels
    /// the monitor and — the call is commented out in `LocalProcess` — never
    /// reports the exit, leaving the tab "connected" for good. It happened in
    /// about one run in three. So the process is watched here as well; whichever
    /// notices first wins, and `processEnded` ignores the second.
    private func watchForExit(of pid: pid_t) {
        exitWatch?.cancel()
        guard pid > 0 else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            var status: Int32 = 0
            // -1 (ECHILD) when SwiftTerm reaped it first; its report then wins.
            let reaped = waitpid(pid, &status, WNOHANG) == pid
            MainActor.assumeIsolated {
                self?.processEnded(exitCode: reaped ? Self.exitCode(fromWaitStatus: status) : nil)
            }
        }
        exitWatch = source
        source.resume()
    }

    /// ssh opens its connection-sharing socket only once it is logged in to
    /// the target, through every jump host — after any host-key question,
    /// password or passphrase, and never for a refused login. So the socket
    /// appearing is the moment of login. The work directory is watched
    /// rather than polled: nothing runs while a password prompt waits.
    private func watchForLogin(controlPath: String, in directory: URL) {
        loginWatch?.cancel()
        let descriptor = Darwin.open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            guard FileManager.default.fileExists(atPath: controlPath) else { return }
            MainActor.assumeIsolated { self?.loggedIn() }
        }
        source.setCancelHandler { Darwin.close(descriptor) }
        loginWatch = source
        source.resume()
        // In case ssh was quicker than the watch.
        if FileManager.default.fileExists(atPath: controlPath) { loggedIn() }
    }

    private func loggedIn() {
        guard loginWatch != nil else { return }
        loginWatch?.cancel()
        loginWatch = nil
        if kind == .s3, let s3Session {
            waitingForS3Jump = false
            connectS3(s3Session)
            return
        }
        isLoggedIn = true
        didLogIn = true
        if kind != .vnc { reconnectAttempts = 0 }
        // Remote desktops use ssh only for their tunnel.
        if kind == .rdp || kind == .vnc {
            openDesktopThroughTunnel()
            return
        }
        // A Telnet tab's too, and it is the server that asks for a login.
        if kind == .telnet {
            openTelnetThroughTunnel()
            return
        }
        if let client = sftp, let journal = client.stageJournal {
            Task { await journal.recover(using: client) }
        }
        browser?.sourceReady()
        onLogin?()
        updateLoadWatch()
    }

    /// The tunnel was in the settings this tab connected with.
    func carriesForward(_ id: UUID) -> Bool {
        plan?.forwards.contains { $0.id == id } ?? false
    }

    /// Runs `ssh -O <operation>` against this tab's connection master, and
    /// hands `done` ssh's complaint, or `nil` once it is done.
    ///
    /// `-F /dev/null`: a client asking the master for a tunnel sends every
    /// tunnel its own config names too, and `ClearAllForwardings` would clear
    /// the one asked for along with them. It needs nothing from a config but
    /// the socket.
    func multiplex(_ operation: String, _ arguments: [String],
                           done: @escaping @MainActor (String?) -> Void) {
        guard let client = sftp else { return done("The session is not connected.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: SSHLaunch.executable)
        process.arguments = ["-F", "/dev/null", "-o", "ControlPath=\(client.controlPath)",
                             "-O", operation] + arguments + [client.alias]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        process.terminationHandler = { finished in
            let succeeded = finished.terminationStatus == 0
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { done(succeeded ? nil : message) }
            }
        }
        do { try process.run() } catch { done(error.localizedDescription) }
    }

    /// Starts or stops reading the server's load to match `watchesLoad`. It
    /// rides the connection master, so it needs ssh logged in.
    private func updateLoadWatch() {
        // An RDP tab's ssh reaches its last jump host, not the desktop's
        // server: its load would have been the bastion's, shown as the
        // desktop's.
        guard kind == .ssh, watchesLoad, isLoggedIn, state.isRunning, !loadIsUnsupported,
              let client = sftp else {
            stopLoadWatch()
            return
        }
        guard loadWatch == nil else { return }
        if ServerLoadPreview.isRequested {
            serverLoad = ServerLoadPreview.snapshot
            serverLoadHistory = ServerLoadPreview.history(endingAt: Date())
            return
        }
        let watch = ServerLoadWatch(
            onLoad: { [weak self] load in
                guard let self else { return }
                let now = Date()
                serverLoad = load.filling(from: serverLoad)
                serverLoadHistory.append(.init(time: now, cpu: load.cpu, memory: load.memoryShare,
                                               receive: load.receiveRate, send: load.sendRate))
                ServerLoad.trimHistory(&serverLoadHistory, endingAt: now)
            },
            onUnsupported: { [weak self] in
                self?.loadIsUnsupported = true
                self?.stopLoadWatch()
            })
        loadWatch = watch
        watch.start(arguments: client.shellArguments(ServerLoadScript.text),
                    diskArguments: client.shellArguments(ServerLoadScript.diskText))
    }

    private func stopLoadWatch() {
        loadWatch?.stop()
        loadWatch = nil
    }

    /// The code a shell would report: the exit status, or 128 + the signal.
    nonisolated static func exitCode(fromWaitStatus status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    fileprivate func processEnded(exitCode: Int32?) {
        guard state.isRunning else { return }
        exitWatch?.cancel()
        exitWatch = nil
        state = .exited(code: exitCode)
        if kind == .vnc { stopFileAccess() }
        isLoggedIn = false
        browser?.transfers.sourceDisconnected()
        if kind == .sftp { browser?.resetForNewSource() }
        if kind == .s3 {
            waitingForS3Jump = false
            s3Login?.cancel()
            s3Client = nil
            s3Forwards.removeAll()
            state = .failed(s3Failure ?? "The SSH tunnel to S3 closed. Check the jump hosts and retry.")
        }
        onEnded?()
        stopLoadWatch()
        serverLoad = nil
        serverLoadHistory.removeAll()
        removeWorkDirectory()
        // A desktop's tunnel gone takes the desktop with it.
        if vnc?.hasStableConnection == true { reconnectAttempts = 0 }
        desktop?.stop()
        vnc?.stop(keepLinuxFilesConfiguration: true)
        let detail = exitCode.map { " (exit code \($0))" } ?? ""
        log?.note((isLocalShell ? "The shell exited" : "Connection closed") + detail)
        if kind == .vnc, vncLaunch?.options.autoReconnect == true, desktopEndReason == nil,
           didLogIn, reconnectAttempts < Self.reconnectDelays.count, !didClose {
            scheduleReconnect()
            return
        }
        if reconnectsAutomatically, desktopEndReason == nil,
           Self.shouldReconnect(exitCode: exitCode, didLogIn: didLogIn, attempts: reconnectAttempts,
                                isLocalShell: isLocalShell, isTunnelOnly: isTunnelOnly,
                                isDesktopOrTelnet: !kind.usesSSHAuthentication) {
            scheduleReconnect()
            return
        }
        let reason: String
        if kubernetesShell != nil, let exitCode, exitCode != 0 {
            reason = "Container shell exited\(detail). Check the error above, exec access and whether /bin/sh is available."
        } else {
            reason = desktopEndReason ?? (isLocalShell ? "The shell exited\(detail)." : "Connection closed\(detail).")
        }
        let again = isLocalShell ? "start it again" : "reconnect"
        desktopEndReason = nil
        terminalView.feed(text: "\r\n\u{1b}[2m\(reason) Press Return to \(again).\u{1b}[0m\r\n")
    }

    /// Starts writing the output to a new file in `folder`. A failure is
    /// said in the terminal, and the tab goes on without a log.
    func startLog(in folder: URL) {
        guard kind.hasTerminal, log == nil else { return }
        do {
            let made = try SessionLog(folder: folder, title: title, address: address)
            log = made
            lastLogURL = made.url
        } catch {
            terminalView.feed(text: "\r\n\u{1b}[31mCould not start the log in \(folder.path): \(error.localizedDescription)\u{1b}[0m\r\n")
        }
    }

    func stopLog() {
        log?.close()
        log = nil
    }

    /// Waits, then for a network, then connects as Return would. Return
    /// meanwhile connects at once (`restart` cancels the wait).
    private func scheduleReconnect() {
        let delay = Self.reconnectDelays[min(reconnectAttempts, Self.reconnectDelays.count - 1)]
        reconnectAttempts += 1
        terminalView.feed(text: "\r\n\u{1b}[2mConnection lost. Reconnecting in \(delay) s — press Return to reconnect now.\u{1b}[0m\r\n")
        reconnect = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            if !NetworkWatch.shared.isOnline {
                self?.terminalView.feed(text: "\u{1b}[2mWaiting for the network…\u{1b}[0m\r\n")
                await NetworkWatch.shared.untilOnline()
            }
            guard !Task.isCancelled, let self, !self.state.isRunning else { return }
            // `restart` cancels `reconnect`, this task; it has nothing left to do.
            self.reconnect = nil
            self.restart(automatically: true)
        }
    }

    fileprivate func sizeChanged(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }

    // MARK: - Files and environment

    /// Short on purpose: the askpass socket lives in here, and a Unix socket's
    /// path must fit in 104 bytes.
    private static func makeWorkDirectory() throws -> URL {
        let name = "sb-" + UUID().uuidString.prefix(8).lowercased()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    /// ssh refuses a config file that others can write to, and this one names
    /// keys, so it is created readable by the owner alone.
    private static func writePrivate(_ text: String, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func removeWorkDirectory() {
        loginWatch?.cancel()
        loginWatch = nil
        askpass?.stop()
        askpass = nil
        guard let workDirectory else { return }
        try? FileManager.default.removeItem(at: workDirectory)
        self.workDirectory = nil
        sftpStageJournal = nil
    }

    /// The app's own environment — which is where `SSH_AUTH_SOCK` comes from,
    /// and without it the agent is invisible — with the terminal's settings on top.
    static func environment(extra: [String: String]) -> [String] {
        var values = ProcessInfo.processInfo.environment
        values["TERM"] = "xterm-256color"
        values["COLORTERM"] = "truecolor"
        if values["LANG"] == nil { values["LANG"] = "en_US.UTF-8" }
        for (key, value) in extra { values[key] = value }
        return values.map { "\($0.key)=\($0.value)" }.sorted()
    }
}

/// SwiftTerm's view, told what to do with keystrokes once ssh has gone: they
/// would otherwise be written into a closed pseudo-terminal and vanish.
final class SSHTerminalView: LocalProcessTerminalView {
    var onInputWhileStopped: ((ArraySlice<UInt8>) -> Void)?
    /// Theme and font last applied, so `TerminalStyle` repaints only on change.
    var appliedStyle: String?
    /// Copy a selection to the clipboard as soon as it is made.
    var copyOnSelect = true
    /// Tests use a private pasteboard to keep terminal copy and paste isolated.
    var terminalPasteboard: NSPasteboard = .general
    private var pendingCopy: Task<Void, Never>?

    var rightClickPastes = false
    var confirmMultilinePaste = true
    var bellMode: ThemeStore.BellMode = .sound

    /// Set while a find moves the selection. A match is shown as a selection,
    /// and with no mouse button down copy-on-select would put every match on
    /// the clipboard.
    private var isFinding = false

    /// Selects the next match of `term` and scrolls to it. `upward` searches
    /// toward older output. Returns whether anything matched.
    @discardableResult
    func find(_ term: String, upward: Bool, caseSensitive: Bool) -> Bool {
        guard !term.isEmpty else { return false }
        isFinding = true
        defer { isFinding = false }
        // Before the search moves the selection, so the redraw it asks for
        // already uses the match's colors.
        showsMatch = true
        let options = SearchOptions(caseSensitive: caseSensitive)
        highlightFind(term, caseSensitive: caseSensitive)
        return upward ? findPrevious(term, options: options) : findNext(term, options: options)
    }

    /// Preview every visible occurrence without moving the viewport or selection.
    func highlightFind(_ term: String, caseSensitive: Bool) {
        searchHighlightOptions = SearchOptions(caseSensitive: caseSensitive)
        searchHighlightTerm = term
    }

    /// Drops the match highlight and the search position.
    func endFind() {
        isFinding = true
        defer { isFinding = false }
        clearSearch(clearSelection: showsMatch)
        showsMatch = false
    }

    struct SelectionStyle {
        var fill: NSColor
        /// `nil` keeps each cell's own text color.
        var text: NSColor?
    }

    /// Set by `TerminalStyle`. SwiftTerm shows a find match as the selection,
    /// so the view switches between the two as the selection changes hands:
    /// a match is a solid fill with its own text color; a mouse selection
    /// uses the theme's accent tint and, in light themes, a dark foreground.
    var selectionStyle = SelectionStyle(fill: .selectedTextBackgroundColor) {
        didSet { applySelectionStyle() }
    }
    var matchStyle = SelectionStyle(fill: .findHighlightColor, text: .black) {
        didSet { applySelectionStyle() }
    }
    /// Whether the selection on screen is a find match.
    private(set) var showsMatch = false {
        didSet { if showsMatch != oldValue { applySelectionStyle() } }
    }

    private func applySelectionStyle() {
        let style = showsMatch ? matchStyle : selectionStyle
        selectedTextBackgroundColor = style.fill
        selectedTextForegroundColor = style.text
        needsDisplay = true
    }

    /// History kept above the screen. Shrinking it drops the oldest lines.
    var scrollbackLines: Int {
        get { getTerminal().options.scrollback }
        set {
            guard newValue != getTerminal().options.scrollback else { return }
            getTerminal().changeHistorySize(newValue)
        }
    }

    /// Keyword highlighting; changing it repaints what is on screen.
    var highlightMode: KeywordHighlighter.Mode = .off {
        didSet {
            guard highlightMode != oldValue else { return }
            // Other rules: what was scanned before says nothing now.
            painter.forget()
            scheduleHighlight()
        }
    }
    private let painter = HighlightPainter()
    private var highlightScheduled = false

    /// New output is highlighted in passes at most every 30 ms: `cat` of a big
    /// file arrives in hundreds of chunks, and one pass over the screen per
    /// chunk would be wasted work on text already scrolled past.
    /// Output as it arrives, for the tab's log.
    var onOutput: ((ArraySlice<UInt8>) -> Void)?

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onOutput?(slice)
        scheduleHighlight()
    }

    private func scheduleHighlight() {
        guard highlightMode != .off, !highlightScheduled else { return }
        highlightScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            MainActor.assumeIsolated { self?.highlightNow() }
        }
    }

    /// One pass over the visible rows. Public for tests.
    func highlightNow() {
        highlightScheduled = false
        let rules = KeywordHighlighter.rules(for: highlightMode)
        // Only the rows it recoloured; the whole view was redrawn before.
        if let rows = painter.paint(getTerminal(), rules: rules) { setNeedsDisplay(rows: rows) }
    }
    /// What "Sound" plays. A test swaps it to count rings instead of beeping.
    var playBell: () -> Void = { NSSound.beep() }
    private var lastBell: Date = .distantPast
    private var flashLayer: CALayer?

    /// A held Tab or a script can ring dozens of times a second; one ring per
    /// burst is the signal, the rest is noise.
    static let bellGap: TimeInterval = 0.1

    override func bell(source: Terminal) {
        let now = Date()
        guard bellMode != .off, now.timeIntervalSince(lastBell) >= Self.bellGap else { return }
        lastBell = now
        switch bellMode {
        case .sound: playBell()
        case .flash: flash()
        case .off: break
        }
    }

    /// A quick wash of the text colour over the terminal, fading out.
    private func flash() {
        wantsLayer = true
        guard let host = layer else { return }
        let overlay = flashLayer ?? {
            let made = CALayer()
            made.opacity = 0
            host.addSublayer(made)
            flashLayer = made
            return made
        }()
        overlay.frame = host.bounds
        overlay.backgroundColor = nativeForegroundColor.withAlphaComponent(0.18).cgColor
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.25
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        overlay.add(fade, forKey: "bell")
    }

    /// The flash's layer, for tests.
    var bellFlashLayer: CALayer? { flashLayer }
    /// "Don't ask again" in the paste confirmation turns the setting off.
    var onStopConfirmingPaste: (() -> Void)?
    private var appliedCursor: CursorStyle?

    /// Shape and blink, applied only when they change. A program can still set
    /// its own shape while it runs — vim does — as in any terminal.
    func applyCursor(shape: ThemeStore.CursorShape, blinks: Bool) {
        let style = Self.cursorStyle(shape: shape, blinks: blinks)
        guard appliedCursor != style else { return }
        appliedCursor = style
        getTerminal().setCursorStyle(style)
    }

    static func cursorStyle(shape: ThemeStore.CursorShape, blinks: Bool) -> CursorStyle {
        switch (shape, blinks) {
        case (.block, true): .blinkBlock
        case (.block, false): .steadyBlock
        case (.underline, true): .blinkUnderline
        case (.underline, false): .steadyUnderline
        case (.bar, true): .blinkBar
        case (.bar, false): .steadyBar
        }
    }

    /// With "Paste" chosen, a plain right-click pastes; ⌃ or ⇧ with it still
    /// opens the menu, so Copy and Select All stay reachable.
    static func rightClickPastes(modifiers: NSEvent.ModifierFlags, setting: Bool) -> Bool {
        setting && modifiers.intersection([.control, .shift]).isEmpty
    }

    override func rightMouseDown(with event: NSEvent) {
        if Self.rightClickPastes(modifiers: event.modifierFlags, setting: rightClickPastes) {
            paste(self)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    /// More than one line — one line that ends in a newline is still one line,
    /// just copied whole.
    static func needsPasteConfirmation(for text: String) -> Bool {
        let normalized = terminalPasteText(text)
        let trimmed = normalized.hasSuffix("\r") ? normalized.dropLast() : normalized[...]
        return trimmed.contains("\r")
    }

    private static func terminalPasteText(_ text: String) -> String {
        // Terminal Enter is CR. Nano can ignore LF in a bracketed paste or
        // interpret it as Ctrl-J outside one. CRLF represents one line break.
        text.replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
    }

    /// ⌘V, the menu's Paste and a right-click paste all arrive here. Several
    /// lines ask first, as a sheet on the window — each line would otherwise
    /// run as a command the moment it lands.
    override func paste(_ sender: Any) {
        guard process.running,
              let text = terminalPasteboard.string(forType: .string) else { return }
        guard confirmMultilinePaste,
              Self.needsPasteConfirmation(for: text),
              let window else {
            sendPaste(text)
            return
        }
        let lines = text.split(whereSeparator: \.isNewline)
        let alert = NSAlert()
        alert.messageText = "Paste \(lines.count) lines?"
        let preview = lines.prefix(4).joined(separator: "\n")
        alert.informativeText = preview + (lines.count > 4 ? "\n…" : "")
            + "\n\nEach line may run as a command as soon as it is pasted."
        alert.addButton(withTitle: "Paste")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if alert.suppressionButton?.state == .on { self.onStopConfirmingPaste?() }
                if response == .alertFirstButtonReturn { self.sendPaste(text) }
            }
        }
    }

    /// A snippet, as typed: to this tab's program, and through broadcast
    /// input to the other panes, as a paste is.
    func sendSnippet(_ snippet: Snippet) {
        sendUserAction(snippet.keystrokes)
    }

    /// Menu and snippet clicks count as input even during a mouse event.
    private func sendUserAction(_ text: String) {
        isSendingAction = true
        defer { isSendingAction = false }
        send(txt: text)
    }

    func sendPaste(_ text: String) {
        guard process.running, !text.isEmpty else { return }
        let normalized = Self.terminalPasteText(text)
        receivePaste(normalized)
        onUserPaste?(normalized)
    }

    /// Each receiving program negotiates bracketed paste independently.
    func receivePaste(_ normalized: String) {
        guard process.running else { return }
        isSendingPaste = true
        defer { isSendingPaste = false }
        if getTerminal().bracketedPasteMode {
            send(txt: "\u{1b}[200~" + normalized + "\u{1b}[201~")
        } else {
            send(txt: normalized)
        }
    }

    /// Right-click: Copy, Paste, Select All — whether or not copy-on-select is
    /// on, as in Terminal and iTerm. Paste is the part copy-on-select never
    /// covered. SwiftTerm leaves right-clicks to NSView, which asks for this.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copy = NSMenuItem(title: "Copy", action: #selector(menuCopy), keyEquivalent: "c")
        copy.isEnabled = getSelection()?.isEmpty == false
        let paste = NSMenuItem(title: "Paste", action: #selector(menuPaste), keyEquivalent: "v")
        paste.isEnabled = process.running && terminalPasteboard.availableType(from: [.string]) != nil
        let all = NSMenuItem(title: "Select All", action: #selector(menuSelectAll), keyEquivalent: "a")
        for item in [copy, paste, all] {
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func menuCopy() { copy(self) }
    @objc private func menuPaste() { paste(self) }
    @objc private func menuSelectAll() { selectAll(nil) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return getSelection()?.isEmpty == false
        case #selector(paste(_:)): return process.running
        case #selector(undo(_:)): return canSendUndo
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // Command is Super in the kitty keyboard protocol. Let the program undo
    // its own edit, including pastes that it represents as a single token.
    private static let commandZ = "\u{1b}[122;9u"
    private var canSendUndo: Bool { process.running && getTerminal().reportsCommandKeys }

    @objc func undo(_ sender: Any?) {
        guard canSendUndo else { return }
        sendUserAction(Self.commandZ)
    }

    override func copy(_ sender: Any) {
        guard let text = getSelection(), !text.isEmpty else { return }
        terminalPasteboard.clearContents()
        terminalPasteboard.setString(text, forType: .string)
    }

    /// Keep a manual selection available through redraws until the user copies it.
    override func mouseUp(with event: NSEvent) {
        if isShiftSelecting && !isFinding {
            if copyOnSelect { copy(self) }
            else { preserveShiftSelection() }
        }
        super.mouseUp(with: event)
    }

    /// Coalesce other selection changes into a single clipboard entry.
    override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        if !isFinding { showsMatch = false }
        pendingCopy?.cancel()
        guard copyOnSelect, selectionActive, !isFinding, !isShiftSelecting else { return }
        pendingCopy = Task { @MainActor [weak self] in
            for _ in 0..<600 where NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled, self.copyOnSelect, !self.isFinding else { return }
            self.copy(self)
        }
    }

    /// Return was sent to a live shell — see `FileBrowser.terminalMayHaveMoved`.
    var onReturnWhileRunning: (() -> Void)?
    /// Keystrokes and snippets, without terminal replies or mouse reports.
    var onUserInput: ((ArraySlice<UInt8>) -> Void)?
    var onUserPaste: ((String) -> Void)?

    /// The terminal answering the program — a cursor position, colours,
    /// focus in and out — comes through `send(source: TerminalView, …)`
    /// like typing does. Those answers belong to this terminal's state
    /// alone, so they are marked here and never broadcast.
    private var isReplying = false
    private var isSendingAction = false
    private var isSendingPaste = false
    private var isScrolling = false

    override func scrollWheel(with event: NSEvent) {
        isScrolling = true
        defer { isScrolling = false }
        super.scrollWheel(with: event)
    }

    /// The event being handled; replaceable so a test can hand it one.
    var eventInProgress: () -> NSEvent? = { NSApp.currentEvent }

    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        isReplying = true
        defer { isReplying = false }
        super.send(source: source, data: data)
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if process.running {
            super.send(source: source, data: data)
            if data.contains(13), !isSendingPaste || !getTerminal().bracketedPasteMode {
                onReturnWhileRunning?()
            }
            if isUserInput { onUserInput?(data) }
        } else {
            onInputWhileStopped?(data)
        }
    }

    /// Typed or pasted: not a reply, and not a mouse report — a click or the
    /// wheel in vim or htop is sent too, and means nothing to another pane.
    private var isUserInput: Bool {
        if isReplying || isSendingPaste || isScrolling { return false }
        if isSendingAction { return true }
        switch eventInProgress()?.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
             .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel:
            return false
        default:
            return true
        }
    }

    /// Input broadcast from another pane: straight to the program, as if typed
    /// here, without being broadcast again.
    func receiveBroadcast(_ data: ArraySlice<UInt8>) {
        guard process.running, !data.isEmpty else { return }
        // A shell beside an enhanced keyboard application may read CSI u as text.
        if data.elementsEqual(Self.commandZ.utf8), !canSendUndo { return }
        scroll(toPosition: 1)
        process.send(data: data)
        if data.contains(13) { onReturnWhileRunning?() }
    }
}

/// Collects the ssh of a tab that has gone, whenever it exits, without
/// telling anyone: there is no tab left to tell.
final class ProcessReaper: @unchecked Sendable {
    static let shared = ProcessReaper()

    private let queue = DispatchQueue(label: "com.pavelkhorenyan.Termstead.reaper")
    /// Touched only on `queue`. A source is kept until its process is
    /// collected: one let go stops watching.
    private var watching: [pid_t: any DispatchSourceProcess] = [:]

    func collect(_ pid: pid_t) {
        guard pid > 0 else { return }
        queue.async { [self] in
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            source.setEventHandler { [self] in finish(pid) }
            watching[pid] = source
            source.resume()
            // It may have exited before the watch began, and then nothing fires.
            finish(pid)
        }
    }

    /// Done once `waitpid` has it, or once there is nothing to collect —
    /// SwiftTerm may have got there first.
    private func finish(_ pid: pid_t) {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        guard result == pid || (result == -1 && errno == ECHILD) else { return }
        watching.removeValue(forKey: pid)?.cancel()
    }
}

/// Receives SwiftTerm's process callbacks. SwiftTerm is built in Swift 5 mode
/// and its delegate protocol is not actor-isolated; it delivers on the main
/// queue (the `LocalProcess` default), which is what `assumeIsolated` relies on.
private final class ProcessRelay: LocalProcessTerminalViewDelegate {
    weak var owner: Connection?

    init(owner: Connection) { self.owner = owner }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        let owner = owner
        MainActor.assumeIsolated { owner?.sizeChanged(columns: newCols, rows: newRows) }
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        // SwiftTerm hands over the raw `waitpid` status, not the exit code.
        let owner = owner
        let code = exitCode.map(Connection.exitCode(fromWaitStatus:))
        MainActor.assumeIsolated { owner?.processEnded(exitCode: code) }
    }
}
