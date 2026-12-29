import CryptoKit
import Foundation

extension SessionStore {
    private static func sampleID(_ name: String) -> UUID {
        let digest = SHA256.hash(data: Data("termstead.sample.\(name)".utf8))
        return digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private static let labKubernetes = Session(id: "lab-kubernetes", user: "", host: "", port: 443,
                                               icon: .container, auth: .password, keyPath: "",
                                               sessionKind: .kubernetes, persistentID: sampleID("lab-kubernetes"))

    static func kubeconfigForLab(_ session: Session) -> String? {
        guard DevelopmentLaunch.isActive, session == labKubernetes else { return nil }
        return """
        apiVersion: v1
        kind: Config
        clusters:
        - name: production
          cluster: {server: "http://127.0.0.1:18081"}
        - name: staging
          cluster: {server: "http://127.0.0.1:18081"}
        contexts:
        - name: prod
          context: {cluster: production, namespace: tools}
        - name: stage
          context: {cluster: staging, namespace: default}
        current-context: prod
        """
    }

    // TestLab/s3.py runs independently of the Docker hosts.
    private static let labS3 = Session(id: "lab-s3", user: "example", host: "http://127.0.0.1:19091",
                                       port: 19091, icon: .cloud, auth: .password, keyPath: "",
                                       sessionKind: .s3, s3Options: S3Options(bucket: "termstead-lab"),
                                       persistentID: sampleID("lab-s3"))

    private static let labBuckets = Session(id: "lab-s3-buckets", user: "example", host: "http://127.0.0.1:19091",
                                            port: 19091, icon: .cloud, auth: .password, keyPath: "",
                                            sessionKind: .s3, s3Options: S3Options(),
                                            persistentID: sampleID("lab-s3-buckets"))

    static func s3LabSecret(for session: Session) -> String? {
        // Never substitute lab credentials for a user's session with the same name.
        guard DevelopmentLaunch.isActive, session == labS3 || session == labBuckets else { return nil }
        return "example-secret"
    }

    /// The tree the reference mockup ships with. Its addresses are made up;
    /// it exists for development and screenshots, reachable from the Debug menu.
    static func sample() -> SessionStore {
        let sessions: [String: Session] = [
            "prod-web-01": Session(id: "prod-web-01", user: "deploy", host: "10.0.1.12", port: 22,
                                   icon: .globe),
            "db-primary": Session(id: "db-primary", user: "postgres", host: "10.0.2.5", port: 22,
                                  icon: .database,
                                  jumps: [JumpHost(host: "bastion-01")]),
            "prod-web-02": Session(id: "prod-web-02", user: "deploy", host: "10.0.1.13", port: 22,
                                   icon: .server,
                                   jumps: [JumpHost(host: "bastion-01",
                                                    auth: .key,
                                                    keyPath: "~/.ssh/id_ed25519_bastion"),
                                           JumpHost(host: "nat-gw")]),
            "staging-app": Session(id: "staging-app", user: "ubuntu", host: "stage.internal", port: 22,
                                   icon: .container),
            "raspberry-pi": Session(id: "raspberry-pi", user: "pi", host: "192.168.1.40", port: 22,
                                    icon: .chip),
            // No color: Pavel wants nas left plain.
            "nas": Session(id: "nas", user: "admin", host: "nas.local", port: 2222,
                           icon: .drive),
        ]

        let tree: [SessionGroup] = [
            SessionGroup(id: "production", name: "Production", colorID: nil, children: [
                .group(SessionGroup(id: "web", name: "Web", colorID: "red", children: [
                    .session("prod-web-01"),
                    .group(SessionGroup(id: "canary", name: "Canary", colorID: "orange", children: [
                        .session("prod-web-02"),
                    ])),
                ])),
                .group(SessionGroup(id: "db", name: "Databases", colorID: "violet", children: [
                    .session("db-primary"),
                ])),
            ]),
            SessionGroup(id: "staging", name: "Staging", colorID: nil, children: [
                .session("staging-app"),
            ]),
            SessionGroup(id: "home", name: "Home", colorID: nil, children: [
                .group(SessionGroup(id: "lab", name: "Lab", colorID: "mint", children: [
                    .session("raspberry-pi"),
                ])),
                .session("nas"),
            ]),
        ]

        let lab = testLab()
        // The sample tree is rebuilt at launch, but its saved workspaces persist.
        let samples = sessions.merging(lab.sessions.map { ($0.id, $0) }) { first, _ in first }
        let store = SessionStore(
            tree: tree + [lab.group],
            sessions: samples.mapValues { session in
                var sample = session
                sample.persistentID = sampleID(session.id)
                return sample
            },
            selectedID: "prod-web-01",
            pinnedIDs: ["prod-web-01", "db-primary"]
        )
        store.collapsedGroupIDs = ["lab"]
        var directFiles = VNCFileAccess()
        directFiles.user = "lab"
        directFiles.port = 2203
        directFiles.keyPath = "~/.ssh/termstead-lab"
        store.setVNCFileAccess("lab-vnc", access: directFiles)
        var jumpedFiles = directFiles
        jumpedFiles.host = "vnc"
        jumpedFiles.port = 22
        store.setVNCFileAccess("lab-vnc-via-bastion", access: jumpedFiles)
        return store
    }

    /// Sessions for the Docker test lab in `TestLab/` (`./lab.sh up`), which
    /// unlike the rest of the sample data can really be connected to. User
    /// `lab`, password `lab`, key `~/.ssh/termstead-lab`.
    ///
    ///     127.0.0.1:2201 ─▶ direct
    ///     127.0.0.1:2202 ─▶ bastion ─▶ app              (lab-app-1-jump)
    ///                     bastion ─▶ middle ─▶ db     (lab-db-2-jumps, …-typed)
    ///     127.0.0.1:2323 ─▶ direct, Telnet              (lab-telnet)
    ///     127.0.0.1:2202 ─▶ bastion ─▶ app, Telnet      (lab-telnet-via-bastion)
    ///     127.0.0.1:3390 ─▶ rdp                        (lab-rdp; RDP)
    ///                     bastion ─▶ rdp:3389         (lab-rdp-via-bastion)
    static let vaultLab = VaultProfile(id: sampleID("vault-profile"), address: "http://127.0.0.1:8200",
                                       username: "termstead", credential: "lab", name: "Lab Vault")
    static let oidcLab = VaultProfile(id: sampleID("vault-oidc-profile"), address: "http://127.0.0.1:8200",
                                      name: "Lab Vault OIDC", oidcRole: "termstead")
    static let labVaultProfiles = [vaultLab, oidcLab]

    private static let vaultSession = Session(id: "lab-vault", user: "lab", host: "127.0.0.1", port: 2201,
        icon: .shield, auth: .password, persistentID: sampleID("lab-vault"),
        vault: VaultReference(path: "secret/termstead/direct", profileID: vaultLab.id))

    private static let vaultCertificate = Session(id: "lab-vault-cert", user: "lab", host: "127.0.0.1",
        port: 2201, icon: .shield, auth: .key, keyPath: "~/.ssh/termstead-lab-vault",
        persistentID: sampleID("lab-vault-cert"),
        vault: VaultReference(path: "ssh", profileID: vaultLab.id, signingRole: "termstead"))

    static func labVaultProfile(for session: Session) -> VaultProfile? {
        guard DevelopmentLaunch.isActive,
              let lab = labVaultProfiles.first(where: { $0.id == session.vault?.profileID }),
              session.host == "127.0.0.1" else { return nil }
        switch session.kind {
        case .ssh, .sftp: return session.port == 2201 ? lab : nil
        case .rdp: return session.port == 3390 ? lab : nil
        case .vnc: return session.port == 5901 ? lab : nil
        default: return nil
        }
    }

    static func testLab() -> (group: SessionGroup, sessions: [Session]) {
        let key = "~/.ssh/termstead-lab"
        var sftp = Session(id: "lab-sftp", user: "lab", host: "127.0.0.1", port: 2201,
                           icon: .drive, auth: .key, keyPath: key)
        sftp.kind = .sftp
        var signedSFTP = vaultCertificate
        signedSFTP.kind = .sftp
        signedSFTP.id = "lab-vault-sftp"
        signedSFTP.persistentID = sampleID(signedSFTP.id)
        signedSFTP.icon = .drive
        var oidc = vaultCertificate
        oidc.id = "lab-vault-oidc"
        oidc.persistentID = sampleID(oidc.id)
        oidc.vault?.profileID = oidcLab.id
        var sessions = [
            sftp, signedSFTP, oidc,
            labS3, labBuckets, labKubernetes, vaultSession, vaultCertificate,
            Session(id: "lab-direct", user: "lab", host: "127.0.0.1", port: 2201,
                    icon: .server, auth: .key, keyPath: key),
            Session(id: "lab-direct-password", user: "lab", host: "127.0.0.1", port: 2201,
                    icon: .terminal, auth: .password, keyPath: key),
            Session(id: "lab-direct-passphrase", user: "lab", host: "127.0.0.1", port: 2201,
                    icon: .monitor, auth: .key, keyPath: "~/.ssh/termstead-lab-passphrase"),
            Session(id: "lab-bastion", user: "lab", host: "127.0.0.1", port: 2202,
                    icon: .shield, auth: .key, keyPath: key),
            // One jump, named after the saved bastion session.
            Session(id: "lab-app-1-jump", user: "lab", host: "app", port: 22,
                    icon: .globe, auth: .key, keyPath: key,
                    jumps: [JumpHost(host: "lab-bastion")]),
            // Two jumps: the saved bastion, then middle with the target's key.
            Session(id: "lab-db-2-jumps", user: "lab", host: "db", port: 22,
                    icon: .database, auth: .key, keyPath: key,
                    jumps: [JumpHost(host: "lab-bastion"), JumpHost(host: "middle", user: "lab")]),
            // The same two jumps, typed out rather than borrowed from a session.
            Session(id: "lab-db-2-jumps-typed", user: "lab", host: "db", port: 22,
                    icon: .database, auth: .key, keyPath: key,
                    jumps: [JumpHost(host: "127.0.0.1", user: "lab", port: 2202, auth: .key, keyPath: key),
                            JumpHost(host: "middle", user: "lab", port: 22, auth: .key, keyPath: key)]),
            // Passwords at every step: the jump host's and the target's.
            Session(id: "lab-app-password", user: "lab", host: "app", port: 22,
                    icon: .cloud, auth: .password, keyPath: key,
                    jumps: [JumpHost(host: "127.0.0.1", user: "lab", port: 2202, auth: .password)]),
            // One tunnel of each kind (every lab host serves a page on :80):
            //   localhost:8080 → app's own page
            //   localhost:8081 → middle's page, resolved from app
            //   localhost:1080 → SOCKS into the dmz (http://bastion, http://middle)
            //   app:9000       → back to this Mac's localhost:8081, the tunnel
            //                    above, so on app `wget -qO- localhost:9000`
            //                    goes app → Mac → bastion → middle. Nothing on
            //                    the Mac serves it once port forwarding stops.
            Session(id: "lab-app-tunnels", user: "lab", host: "app", port: 22,
                    icon: .router, auth: .key, keyPath: key,
                    jumps: [JumpHost(host: "lab-bastion")],
                    portForwards: [PortForward(kind: .local, listenPort: 8080,
                                               destinationHost: "localhost", destinationPort: 80),
                                   PortForward(kind: .local, listenPort: 8081,
                                               destinationHost: "middle", destinationPort: 80),
                                   PortForward(kind: .dynamic, listenPort: 1080),
                                   PortForward(kind: .remote, listenPort: 9000,
                                               destinationHost: "localhost", destinationPort: 8081)]),
            // direct's busybox telnetd: log in on screen as lab / lab.
            telnetSession(id: "lab-telnet", host: "127.0.0.1", port: 2323),
            // app's, which only the bastion can reach.
            telnetSession(id: "lab-telnet-via-bastion", host: "app", port: 23,
                          jumps: [JumpHost(host: "lab-bastion")]),
            // The lab's xrdp desktop, directly and through the bastion.
            rdpSession(id: "lab-rdp", user: "lab", host: "127.0.0.1", port: 3390, jumps: []),
            vncSession(id: "lab-vnc", host: "127.0.0.1", port: 5901, jumps: []),
            Session(id: "lab-vnc-ssh", user: "lab", host: "127.0.0.1", port: 2203,
                    icon: .server, auth: .key, keyPath: key),
            vncSession(id: "lab-vnc-tls", host: "127.0.0.1", port: 5901, jumps: [], tls: true),
            vncSession(id: "lab-vnc-via-bastion", host: "vnc", port: 5900,
                       jumps: [JumpHost(host: "lab-bastion")]),
            // Another user, so both desktops can be open at once: xrdp keeps
            // one session per user and hands it to the next login.
            rdpSession(id: "lab-rdp-via-bastion", user: "lab2", host: "rdp", port: 3389,
                       jumps: [JumpHost(host: "lab-bastion")]),
        ]
        let group = SessionGroup(id: "testlab", name: "Test lab", colorID: nil, children: [
            .group(SessionGroup(id: "testlab-direct", name: "Direct", colorID: "mint", children: [
                .session("lab-direct"), .session("lab-vault"), .session("lab-vault-cert"), .session("lab-vault-oidc"), .session("lab-vault-sftp"), .session("lab-direct-password"), .session("lab-direct-passphrase"), .session("lab-sftp"),
                .session("lab-s3"), .session("lab-s3-buckets"), .session("lab-kubernetes"),
                .session("lab-rdp"), .session("lab-vnc"), .session("lab-vnc-ssh"), .session("lab-vnc-tls"), .session("lab-telnet"), .session("lab-telnet-via-bastion"),
            ])),
            .group(SessionGroup(id: "testlab-jump", name: "Through jump hosts", colorID: "blue", children: [
                .session("lab-bastion"), .session("lab-app-1-jump"), .session("lab-db-2-jumps"),
                .session("lab-db-2-jumps-typed"), .session("lab-app-password"),
                .session("lab-app-tunnels"), .session("lab-rdp-via-bastion"), .session("lab-vnc-via-bastion"),
            ])),
        ])
        if let device = UserDefaults.standard.string(forKey: "sb-serial-device"), SerialOptions.validPath(device) {
            var serial = Session(id: "lab-serial", user: "", host: device, port: 22, icon: .router)
            serial.kind = .serial
            serial.serialOptions = SerialOptions()
            serial.persistentID = sampleID(serial.id)
            sessions.append(serial)
            var lab = group
            lab.children.append(.session(serial.id))
            return (lab, sessions)
        }
        return (group, sessions)
    }

    private static func telnetSession(id: String, host: String, port: Int,
                                      jumps: [JumpHost] = []) -> Session {
        var session = Session(id: id, user: "", host: host, port: port, icon: .router, jumps: jumps)
        session.kind = .telnet
        return session
    }

    private static func vncSession(id: String, host: String, port: Int, jumps: [JumpHost], tls: Bool = false) -> Session {
        var session = Session(id: id, user: "", host: host, port: port, icon: .monitor,
                              auth: .password, jumps: jumps)
        session.kind = .vnc
        session.vnc = VNCOptions()
        if tls { session.vnc.security = .tls }
        return session
    }

    private static func rdpSession(id: String, user: String, host: String, port: Int,
                                   jumps: [JumpHost]) -> Session {
        var session = Session(id: id, user: user, host: host, port: port, icon: .monitor,
                              auth: .password, jumps: jumps)
        session.kind = .rdp
        session.rdp = RDPOptions()
        return session
    }
}
