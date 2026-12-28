import Foundation

/// One hop in a session's ProxyJump chain.
///
/// Each hop authenticates on its own terms: a bastion often takes a different
/// key from the host behind it. `.session` means "whatever the session itself
/// uses", which is the common case and so the default.
struct JumpHost: Identifiable, Hashable, Codable, Sendable {
    enum Auth: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
        case session, key, password

        var id: String { rawValue }

        var label: String {
            switch self {
            case .session: "Same as session"
            case .key: "Key"
            case .password: "Password"
            }
        }

        /// For the segmented control on a hop's row, where "Same as session"
        /// does not fit beside the reordering buttons.
        var shortLabel: String {
            self == .session ? "Session" : label
        }
    }

    /// Saved with the session: it names the hop's Keychain entry, so a hop keeps
    /// its password when the chain is reordered.
    var id = UUID()
    /// A host name or address, or the name of a saved session. A pasted
    /// `user@host:port` still works: `SSHLaunch` splits it, and the fields
    /// below win over whatever it contained.
    var host: String {
        didSet {
            // Typing another host explicitly replaces the saved-session link.
            if host != oldValue { sessionIdentity = nil }
        }
    }
    /// Empty leaves the user name to ssh and `~/.ssh/config`; for a hop named
    /// after a saved session, to that session.
    var user: String = ""
    /// `nil` works the same way: ssh's default, or the saved session's.
    var port: Int?
    var auth: Auth = .session
    /// Only meaningful while `auth` is `.key`.
    var keyPath: String = Session.defaultKeyPath
    /// A saved session's permanent identity. `host` remains its readable name;
    /// old files are linked by name when the session tree is loaded.
    var sessionIdentity: UUID? = nil

    /// The host on its own, for the chain summary and the route chips.
    var hostPart: String {
        let typed = host.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return "…" }
        let afterUser = typed.split(separator: "@").last.map(String.init) ?? typed
        return afterUser.split(separator: ":").first.map(String.init) ?? "…"
    }
}

/// One tunnel opened alongside a session's shell: ssh's `-L`, `-R` or `-D`.
struct PortForward: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
        case local, remote, dynamic

        var id: String { rawValue }

        var label: String {
            switch self {
            case .local: "Local"
            case .remote: "Remote"
            case .dynamic: "SOCKS"
            }
        }

        /// Which side listens: this Mac for local and SOCKS, the server for remote.
        var listenSide: String { self == .remote ? "server" : "this Mac" }
        /// Which side the destination is resolved from.
        var destinationSide: String { self == .remote ? "this Mac" : "server" }
    }

    var id = UUID()
    var kind: Kind = .local
    /// Empty listens on the loopback interface only, ssh's default. `*` or an
    /// address opens the port to others (for `-R`, only if the server's
    /// `GatewayPorts` allows it).
    var bindAddress: String = ""
    var listenPort: Int?
    /// Unused for SOCKS, where every connection names its own destination.
    var destinationHost: String = "localhost"
    var destinationPort: Int?

    /// "8080 → db:5432", for the form and the status bar.
    var summary: String {
        let listen = listenPort.map(String.init) ?? "…"
        if kind == .dynamic { return "SOCKS \(listen)" }
        let host = destinationHost.trimmingCharacters(in: .whitespaces)
        let destination = "\(host.isEmpty ? "…" : host):\(destinationPort.map(String.init) ?? "…")"
        return kind == .local ? "\(listen) → \(destination)" : "server \(listen) → \(destination)"
    }

    /// Where a browser on this Mac reaches a local tunnel: its own address
    /// and port, over https when it leads to 443. `nil` for the other kinds —
    /// a remote tunnel listens on the server, a SOCKS one is a proxy.
    var browserURL: URL? {
        guard kind == .local, let port = listenPort else { return nil }
        var host = bindAddress.trimmingCharacters(in: .whitespaces)
        // Every interface, or none named: this Mac's own.
        if host.isEmpty || host == "*" || host == "0.0.0.0" || host == "::" { host = "localhost" }
        if host.contains(":") { host = "[\(host)]" }
        let scheme = destinationPort == 443 ? "https" : "http"
        return URL(string: "\(scheme)://\(host):\(port)/")
    }

    /// Nothing typed yet: dropped on save rather than kept as a blank row.
    var isBlank: Bool {
        listenPort == nil && destinationPort == nil
            && bindAddress.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// What a session opens: a terminal, a file browser, or a remote desktop.
enum SessionKind: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case ssh, sftp, rdp, telnet, vnc, s3, serial

    var id: String { rawValue }
    var label: String {
        switch self {
        case .ssh: "SSH"
        case .sftp: "SFTP"
        case .serial: "Serial"
        case .s3: "S3"
        case .rdp: "RDP"
        case .telnet: "Telnet"
        case .vnc: "VNC"
        }
    }
    var defaultPort: Int {
        switch self {
        case .ssh, .sftp: 22
        case .serial: 22
        case .s3: 443
        case .rdp: 3389
        case .telnet: 23
        case .vnc: 5900
        }
    }
    /// What a new session of this kind starts out showing.
    var defaultIcon: SessionIcon {
        switch self {
        case .ssh: .server
        case .sftp: .drive
        case .s3: .cloud
        case .rdp, .vnc: .monitor
        case .telnet, .serial: .router
        }
    }
    /// A terminal tab: typing, Find, broadcast input and snippets apply.
    var hasTerminal: Bool { self == .ssh || self == .telnet || self == .serial }

    var isFileBrowser: Bool { self == .sftp || self == .s3 }
    var usesSSHAuthentication: Bool { self == .ssh || self == .sftp }
}

/// Optional SSH login used only by the SFTP panel beside a VNC desktop.
/// Passwords live in Keychain under the owning VNC session's permanent ID.
struct VNCFileAccess: Hashable, Codable, Sendable {
    var host = ""
    var port = 22
    var user = ""
    var auth: SessionAuth = .key
    var keyPath = Session.defaultKeyPath

    init() {}
}

/// How VNC presents the shared desktop, authenticates and transfers input.
struct VNCOptions: Hashable, Codable, Sendable {
    enum Keyboard: String, Codable, CaseIterable, Identifiable, Sendable {
        case linux, windows, macOS
        var id: String { rawValue }
        var label: String { switch self { case .linux: "Linux"; case .windows: "Windows"; case .macOS: "macOS" } }
    }
    enum Quality: String, Codable, CaseIterable, Identifiable, Sendable {
        case automatic, sharp, fast
        var id: String { rawValue }
        var label: String { switch self { case .automatic: "Balanced"; case .sharp: "Sharp"; case .fast: "Fast" } }
    }
    enum Security: String, Codable, CaseIterable, Identifiable, Sendable {
        case standard, tls
        var id: String { rawValue }
        var label: String { self == .tls ? "Require TLS" : "Standard VNC" }
    }
    /// Zero fits the pane; other values are percentages of server pixels.
    var zoom = 0
    var keyboard: Keyboard = .linux
    var quality: Quality = .automatic
    var security: Security = .standard
    var clipboard = true
    var sendClipboard = true
    var receiveClipboard = true
    var viewOnly = false
    var autoReconnect = true
    /// Explicit opt-in: never silently downgrade to an anonymous desktop.
    var allowNoAuth = false
    /// Saved SSH settings for the VNC tab's SFTP file browser. Kept by
    /// permanent identity so renaming a session cannot redirect file access.
    var fileSSHSessionID: UUID? = nil
    /// New sessions keep their SSH file access settings inside the VNC session.
    /// The saved-session link above remains readable for existing sessions.
    var fileAccess: VNCFileAccess? = nil

    init() {}
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        zoom = try values.decodeIfPresent(Int.self, forKey: .zoom) ?? 0
        keyboard = try values.decodeIfPresent(Keyboard.self, forKey: .keyboard) ?? .linux
        quality = try values.decodeIfPresent(Quality.self, forKey: .quality) ?? .automatic
        security = try values.decodeIfPresent(Security.self, forKey: .security) ?? .standard
        clipboard = try values.decodeIfPresent(Bool.self, forKey: .clipboard) ?? true
        sendClipboard = try values.decodeIfPresent(Bool.self, forKey: .sendClipboard) ?? true
        receiveClipboard = try values.decodeIfPresent(Bool.self, forKey: .receiveClipboard) ?? true
        viewOnly = try values.decodeIfPresent(Bool.self, forKey: .viewOnly) ?? false
        autoReconnect = try values.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
        allowNoAuth = try values.decodeIfPresent(Bool.self, forKey: .allowNoAuth) ?? false
        fileSSHSessionID = try values.decodeIfPresent(UUID.self, forKey: .fileSSHSessionID)
        fileAccess = try values.decodeIfPresent(VNCFileAccess.self, forKey: .fileAccess)
    }
}

/// How an RDP session looks and what it shares. Only meaningful while the
/// session's kind is `.rdp`.
struct RDPOptions: Hashable, Codable, Sendable {
    enum Display: Hashable, Codable, Sendable {
        /// The remote desktop follows the tab's size, resized as the tab is.
        case fitTab
        /// A fixed resolution, scaled to fit the tab.
        case fixed(width: Int, height: Int)
    }

    /// Empty for none: a local account, or a domain given as `DOMAIN\user`.
    var domain = ""
    var display: Display = .fitTab
    /// The desktop at the screen's own pixels, scaled 200% so text keeps its
    /// size; off, it is drawn at half the pixels and stretched. It also says
    /// who zooms: the server, sharply (Windows does; xrdp ignores it), or
    /// this Mac, by asking for fewer pixels and stretching them.
    var sharpOnRetina = true
    /// How big everything on the desktop looks, in percent.
    var zoom = 100
    /// Text copied on either side can be pasted on the other.
    var clipboard = true
    var sound = true
    /// A folder on this Mac the server sees as a drive, `~` abbreviated;
    /// empty for none. The server can read and write in it while connected.
    var sharedFolder = ""

    init() {}

    /// Field by field, each optional: a file written before a field existed
    /// still reads, with that field at its default.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = RDPOptions()
        domain = try values.decodeIfPresent(String.self, forKey: .domain) ?? defaults.domain
        display = try values.decodeIfPresent(Display.self, forKey: .display) ?? defaults.display
        sharpOnRetina = try values.decodeIfPresent(Bool.self, forKey: .sharpOnRetina) ?? defaults.sharpOnRetina
        zoom = try values.decodeIfPresent(Int.self, forKey: .zoom) ?? defaults.zoom
        clipboard = try values.decodeIfPresent(Bool.self, forKey: .clipboard) ?? defaults.clipboard
        sound = try values.decodeIfPresent(Bool.self, forKey: .sound) ?? defaults.sound
        sharedFolder = try values.decodeIfPresent(String.self, forKey: .sharedFolder) ?? defaults.sharedFolder
    }
}

/// How a session proves who it is to the server.
enum SessionAuth: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case password, key

    var id: String { rawValue }
    var label: String { self == .password ? "Password" : "Key" }
}

/// Forwarding the agent to the server is independent of using it to sign in.
enum SSHAgentForwarding: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case inherit, off, on

    var id: String { rawValue }
    var label: String {
        switch self {
        case .inherit: "SSH config"
        case .off: "Off"
        case .on: "On"
        }
    }
}

enum SSHX11Forwarding: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case inherit, off, on, trusted

    var id: String { rawValue }
    var label: String {
        switch self {
        case .inherit: "SSH config"
        case .off: "Off"
        case .on: "On"
        case .trusted: "Trusted"
        }
    }

    var isEnabled: Bool { self == .on || self == .trusted }
}

/// A saved server. `id` doubles as the display name, matching the mockup where
/// sessions are keyed by their name.
struct Session: Identifiable, Hashable, Codable, Sendable {
    /// What the key-file field starts out showing for a new session.
    static let defaultKeyPath = "~/.ssh/id_ed25519"

    var id: String
    var user: String
    var host: String
    var port: Int
    var icon: SessionIcon
    var auth: SessionAuth = .key
    /// Only meaningful while `auth` is `.key`.
    var keyPath: String = Session.defaultKeyPath
    /// The ProxyJump chain, in order. Hops carry their own auth settings, which
    /// is why this is a list of values and not the summary string it used to be
    /// — that summary could not survive a round trip through the settings sheet.
    var jumps: [JumpHost] = []
    /// The session's own color: `nil` for none of its own, `"none"`, a palette
    /// id or a custom `#RRGGBB` (see `GroupColor`). Shown only outside colored
    /// groups — inside one the group's wins (`GroupColor.sessionColorID`).
    /// Optional, so files written before sessions had colors still read.
    var colorID: String? = nil
    /// Tunnels opened with the shell. Optional for the same reason as
    /// `colorID`: older files have no such key; read it through `forwards`.
    var portForwards: [PortForward]? = nil
    /// Omit inherited values so older sessions keep following ssh_config.
    var agentForwardingOverride: SSHAgentForwarding? = nil
    var x11ForwardingOverride: SSHX11Forwarding? = nil
    /// `nil` is ssh — every session saved before there was RDP. Read it
    /// through `kind`.
    var sessionKind: SessionKind? = nil
    /// Read through `rdp`; `nil` until an RDP session is saved.
    var rdpOptions: RDPOptions? = nil
    var s3Options: S3Options? = nil
    var vncOptions: VNCOptions? = nil
    var serialOptions: SerialOptions? = nil
    var telnetLineEndingOverride: TelnetLineEnding? = nil
    /// Read through `logs`; `nil` (off) in every file from before logs.
    var logToFile: Bool? = nil
    /// Permanent identity for references from other sessions. The historical
    /// `id` remains the display name and the tree/Keychain key for compatibility.
    /// Assigned on admission to SessionStore, including files from version 1.
    var persistentID: UUID? = nil
    var vault: VaultReference? = nil

    var forwards: [PortForward] {
        get { portForwards ?? [] }
        set { portForwards = newValue.isEmpty ? nil : newValue }
    }

    var agentForwarding: SSHAgentForwarding {
        get { agentForwardingOverride ?? .inherit }
        set { agentForwardingOverride = newValue == .inherit ? nil : newValue }
    }

    var x11Forwarding: SSHX11Forwarding {
        get { x11ForwardingOverride ?? .inherit }
        set { x11ForwardingOverride = newValue == .inherit ? nil : newValue }
    }

    var kind: SessionKind {
        get { sessionKind ?? .ssh }
        // An ssh session writes no key at all, as before there were kinds.
        set { sessionKind = newValue == .ssh ? nil : newValue }
    }

    var rdp: RDPOptions {
        get { rdpOptions ?? RDPOptions() }
        set { rdpOptions = newValue }
    }

    var vnc: VNCOptions {
        get { vncOptions ?? VNCOptions() }
        set { vncOptions = newValue }
    }

    var telnetLineEnding: TelnetLineEnding {
        get { telnetLineEndingOverride ?? .crlf }
        set { telnetLineEndingOverride = newValue == .crlf ? nil : newValue }
    }

    /// Each tab of the session writes its output to a file (`SessionLog`).
    var logs: Bool {
        get { logToFile ?? false }
        set { logToFile = newValue ? true : nil }
    }

    var address: String {
        if kind == .serial { return host }
        if kind == .s3 {
            let bucket = s3Options?.bucket ?? ""
            return bucket.isEmpty ? host : "s3://" + bucket
        }
        if kind == .vnc, user.isEmpty { return "\(host):\(port)" }
        return port == 22 ? "\(user)@\(host)" : "\(user)@\(host):\(port)"
    }

    /// Rendered after the address, e.g. "via bastion-01 → nat-gw". Derived, so
    /// the sidebar, tabs and status bar all follow the chain automatically.
    var jumpSummary: String? {
        let hosts = jumps.map(\.hostPart).filter { $0 != "…" }
        guard !hosts.isEmpty else { return nil }
        return "via " + hosts.joined(separator: " → ")
    }

    /// Sidebar subtitle: address plus the jump chain when there is one.
    var subtitle: String {
        guard let jumpSummary else { return address }
        return "\(address) · \(jumpSummary)"
    }

    /// Status bar form, which always shows the port and the key type.
    var statusAddress: String {
        if kind == .s3 || kind == .serial { return subtitle }
        // Telnet has no user of its own: the server asks for one on screen.
        if kind == .telnet || kind == .vnc {
            let base = "\(kind.rawValue) \(host):\(port)"
            return jumpSummary.map { "\(base) · \($0)" } ?? base
        }
        let base = "\(user)@\(host):\(port)"
        guard let jumpSummary else { return base }
        return "\(base) · \(jumpSummary.replacingOccurrences(of: "via ", with: "via "))"
    }
}

/// A folder in the session tree. Top-level groups are plain folders with no
/// color; anything nested may carry one and passes it down.
struct SessionGroup: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var name: String
    var colorID: String?
    var children: [TreeNode]

    var color: RGB? { GroupColor.rgb(for: colorID) }
}

indirect enum TreeNode: Identifiable, Hashable, Codable, Sendable {
    case group(SessionGroup)
    case session(String)

    var id: String {
        switch self {
        case .group(let group): "group:\(group.id)"
        case .session(let id): "session:\(id)"
        }
    }

    /// Sessions underneath this node, counted recursively and regardless of
    /// whether the branch is collapsed.
    var sessionCount: Int {
        switch self {
        case .session: 1
        case .group(let group): group.children.reduce(0) { $0 + $1.sessionCount }
        }
    }
}
