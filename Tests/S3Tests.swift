import AppKit
import Testing
@testable import Termstead

struct S3Tests {
    private func client(bucket: String = "") throws -> S3Client {
        S3Client(signer: try S3Signer(endpoint: "http://127.0.0.1:19091", options: S3Options(bucket: bucket),
                                      accessKey: "example", secret: "example-secret"))
    }

    @Test func signedRequestMatchesBotocore() throws {
        let signer = try S3Signer(endpoint: "objects.example.com:9443", options: S3Options(),
                                  accessKey: "example", secret: "example-secret", token: "temporary")
        let request = try signer.request("GET", bucket: "media", key: "photos/a b+c%.txt",
                                         query: ["versionId": "x+y", "partNumber": "3"],
                                         date: Date(timeIntervalSince1970: 1735689600))
        #expect(request.url?.absoluteString == "https://objects.example.com:9443/media/photos/a%20b%2Bc%25.txt?partNumber=3&versionId=x%2By")
        #expect(request.value(forHTTPHeaderField: "x-amz-security-token") == "temporary")
        let authorization = try #require(request.value(forHTTPHeaderField: "Authorization"))
        #expect(authorization.hasSuffix("Signature=506fb8ad4b6fbac431d234e5f6b012dd8f4090dc200a8b1079cdbeac7badbb6b"))
    }

    @Test func presignedDownloadMatchesAWSExample() throws {
        // https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sigv4-query-string-auth.html
        let signer = try S3Signer(endpoint: "s3.amazonaws.com:443", options: S3Options(),
                                  accessKey: "AKIAIOSFODNN7EXAMPLE",
                                  secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        let link = try signer.presignedDownloadURL(bucket: "examplebucket", key: "test.txt", expiresIn: 86_400,
                                                    date: Date(timeIntervalSince1970: 1369353600))
        let expected = "https://examplebucket.s3.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256"
            + "&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request"
            + "&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host"
            + "&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"
        #expect(link.absoluteString == expected)
    }

    @Test func presignedDownloadWithTokenMatchesBotocore() throws {
        let signer = try S3Signer(endpoint: "objects.example.com:9443", options: S3Options(region: "auto"),
                                  accessKey: "example", secret: "example-secret", token: "temp+/=")
        let link = try signer.presignedDownloadURL(bucket: "media", key: "photos/а b+c%#.txt", expiresIn: 3600,
                                                    date: Date(timeIntervalSince1970: 1735689600))
        #expect(link.absoluteString.hasPrefix("https://objects.example.com:9443/media/photos/%D0%B0%20b%2Bc%25%23.txt?"))
        #expect(link.absoluteString.contains("&X-Amz-Security-Token=temp%2B%2F%3D&"))
        #expect(link.absoluteString.hasSuffix("X-Amz-Signature=3a28a29f2198f44916f63b414dc6cbae000cfdfe4afaed2a96a6dc802496e3bb"))
        #expect(!link.absoluteString.contains(signer.secret))
    }

    @Test func presignedDownloadScopeAndLifetime() throws {
        let all = try client()
        let scoped = try client(bucket: "media")
        var item = RemoteFile(name: "a", path: "/media/a", kind: .file, size: 12, modified: nil,
                              permissions: "", owner: "", group: "")
        for seconds in [900, 3600, 86_400, 604_800] {
            let link = try all.presignedDownloadURL(for: item, expiresIn: seconds)
            #expect(link.path == "/media/a")
            #expect(link.absoluteString.contains("&X-Amz-Expires=\(seconds)&"))
        }
        for seconds in [0, -1, 604_801] {
            #expect(throws: SFTPError.self) { try all.presignedDownloadURL(for: item, expiresIn: seconds) }
        }
        item.path = "/a"
        #expect(throws: SFTPError.self) { try all.presignedDownloadURL(for: item, expiresIn: 900) }
        #expect(try scoped.presignedDownloadURL(for: item, expiresIn: 900).path == "/media/a")
        item.kind = .directory
        #expect(throws: SFTPError.self) { try scoped.presignedDownloadURL(for: item, expiresIn: 900) }
    }

    @MainActor
    @Test func copyPresignedURLPublishesOnlyOneConcealedDownloadLink() throws {
        let board = NSPasteboard(name: .init("s3-link-\(UUID())"))
        defer { board.releaseGlobally() }
        let browser = FileBrowser(connection: nil)
        browser.pasteboard = board
        browser.clientOverride = try client(bucket: "media")
        var file = RemoteFile(name: "report", path: "/report", kind: .file, size: 12, modified: nil,
                              permissions: "", owner: "", group: "")
        #expect(FileBrowser.LinkLifetime.allCases.map(\.seconds) == [900, 3600, 86400, 604800])
        for lifetime in FileBrowser.LinkLifetime.allCases {
            browser.copyPresignedURL(for: file, lifetime: lifetime)
            let link = try #require(board.string(forType: .string))
            #expect(link.hasPrefix("http://127.0.0.1:19091/media/report?"))
            #expect(link.contains("X-Amz-Expires=\(lifetime.seconds)&"))
            #expect(board.pasteboardItems?.count == 1)
            #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
            #expect(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
            #expect(browser.activities.last?.state == .done)
        }
        let change = board.changeCount
        file.kind = .directory
        browser.copyPresignedURL(for: file, lifetime: .hour)
        #expect(board.changeCount == change)
    }

    @MainActor
    @Test func labCredentialsAreLimitedToTheOriginalLocalFixture() throws {
        var session = try #require(SessionStore.sample().session("lab-s3"))
        #expect(SessionStore.s3LabSecret(for: session) == "example-secret")
        session.host = "https://objects.example.com"
        #expect(SessionStore.s3LabSecret(for: session) == nil)
        session.host = "http://127.0.0.1:19091"
        session.persistentID = UUID()
        #expect(SessionStore.s3LabSecret(for: session) == nil)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func sampleS3SessionOpensWithoutSavingCredentials() async throws {
        let store = SessionStore.sample()
        let tabs = ConnectionStore()
        tabs.connect(sessionID: "lab-s3", in: store)
        let tab = try #require(tabs.active)
        defer { tabs.close(tab.id) }
        for _ in 0..<300 {
            if tab.isLoggedIn || !tab.state.isRunning { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(tab.isLoggedIn)
        #expect(tab.fileBrowser.files.contains { $0.name == "README.md" })
    }

    @Test func endpointsAndAddressing() throws {
        for endpoint in ["https://user:password@host", "http://example.org", "https://example.org/bucket",
                         "example.org?token=a", "https://example.org:90000", ""] {
            #expect(S3Options.endpoint(endpoint) == nil)
        }
        let signer = try S3Signer(endpoint: "s3.amazonaws.com", options: S3Options(), accessKey: "id", secret: "key")
        #expect(try signer.request("GET", bucket: "test", key: "").url?.absoluteString == "https://test.s3.amazonaws.com/")
        #expect(try signer.request("GET", bucket: "test.name", key: "").url?.absoluteString == "https://s3.amazonaws.com/test.name/")
    }

    @Test func bucketScopeAndPaths() throws {
        let scoped = try client(bucket: "one")
        #expect(try scoped.resolve("/two/file").bucket == "one")
        #expect(try scoped.resolve("/two/file").key == "two/file")
        let all = try client()
        #expect(try all.resolve("/two/file").bucket == "two")
        #expect(try all.resolve("/two/file").key == "file")
        for path in ["/", "/bucket", "/bucket/../other", "/bucket//key", "/bucket/.", "relative"] {
            #expect(throws: SFTPError.self) { try all.object(path) }
        }
    }

    @Test func listingDecodesOnceAndKeepsPagingToken() throws {
        let xml = """
        <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
        <EncodingType>url</EncodingType><IsTruncated>true</IsTruncated><NextContinuationToken>ab+/=</NextContinuationToken>
        <CommonPrefixes><Prefix>foo%2Fbar%2F</Prefix></CommonPrefixes>
        <Contents><Key>foo%2F</Key><Size>0</Size></Contents>
        <Contents><Key>foo%2Fa%20%2B%2520</Key><Size>42</Size><ETag>"test"</ETag></Contents></ListBucketResult>
        """
        let page = try S3Client.page(Data(xml.utf8), directory: "/one/foo", prefix: "foo/", buckets: false)
        #expect(page.next == "ab+/=")
        #expect(page.files.map(\.path) == ["/one/foo/bar", "/one/foo/a +%20"])
        #expect(page.files.last?.size == 42)
        #expect(page.files.last?.eTag == "\"test\"")
        for invalid in ["..", "%2F", "%00", "sub%2Fobject"] {
            let body = xml.replacingOccurrences(of: "a%20%2B%2520", with: invalid)
            #expect(throws: SFTPError.self) {
                try S3Client.page(Data(body.utf8), directory: "/one/foo", prefix: "foo/", buckets: false)
            }
        }
    }

    @Test func savedSession() throws {
        var session = Session(id: "media", user: "example", host: "https://objects.example.com", port: 443, icon: .cloud)
        session.kind = .s3
        session.s3Options = S3Options(bucket: "media", region: "auto", addressing: .path)
        let data = try JSONEncoder().encode(session)
        #expect(try JSONDecoder().decode(Session.self, from: data) == session)
        #expect(!session.kind.hasTerminal && !session.kind.usesSSHAuthentication && session.kind.isFileBrowser)
        #expect(session.address == "s3://media")
    }

    // Only the disposable lab bucket, never the user's profiles or saved credentials.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func roundTripAgainstLocalStorage() async throws {
        let all = try client()
        let root = try await all.list("/")
        #expect(root.files.contains { $0.name == "termstead-lab" })
        let storage = try client(bucket: "termstead-lab")
        let folder = "/roundtrip-" + UUID().uuidString
        try await storage.makeDirectory(folder)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        for size in [0, 250, 17 * 1024 * 1024] {
            let name = "тест + % # \(size).bin"
            let data = Data(repeating: 47, count: size)
            let local = temp.appendingPathComponent(name)
            try data.write(to: local)
            try await storage.upload(local, to: folder)
            let listing = try await storage.list(folder)
            let item = try #require(listing.files.first { $0.name == name })
            #expect(item.size == size)
            if size == 250 {
                let url = try storage.presignedDownloadURL(for: item, expiresIn: 900)
                let (bytes, response) = try await URLSession.shared.data(from: url)
                #expect((response as? HTTPURLResponse)?.statusCode == 200)
                #expect(bytes == data)
            }
            try await storage.download(item.path, recursive: false, to: temp, as: "copy-\(size)")
            let downloaded = try Data(contentsOf: temp.appendingPathComponent("copy-\(size)"))
            #expect(downloaded == data)
            try await storage.removeFile(item.path)
        }
        try await storage.removeDirectory(folder)
    }

    @Test func archivePreservesSeparateSecretsOnlyWhenEncrypted() throws {
        let id = UUID()
        var session = Session(id: "objects", user: "key", host: "storage.example.com", port: 443, icon: .cloud)
        session.kind = .s3
        session.persistentID = id
        session.s3Options = S3Options()
        var hop = JumpHost(host: "jump.example.com")
        hop.auth = .password
        session.jumps = [hop]
        let group = SessionGroup(id: "group", name: "Test", children: [.session(session.id)])
        let snapshot = SessionSnapshot(tree: [group], sessions: [session], pinnedIDs: [], collapsedGroupIDs: [])
        let document = try SessionArchive.document(snapshot, credentials: [
            .init(sessionID: id, role: "s3Secret", value: "private-key"),
            .init(sessionID: id, role: "s3Token", value: "temporary-token"),
            .init(sessionID: id, hopID: hop.id, role: "hopPassword", value: "jump-password")
        ])
        #expect(throws: (any Error).self) { try SessionArchive.encode(document) }
        let encrypted = try SessionArchive.encode(document, password: "example")
        let contents = try SessionArchive.decode(encrypted, password: "example")
        let result = try SessionTransfer.plan(contents, into: .empty, conflict: .skip)
        let imported = try #require(result.added.first?.jumps.first)
        #expect(imported.host == hop.host)
        #expect(Set(result.secrets.map(\.account)) == [
            S3Options.secretAccount(id), S3Options.tokenAccount(id), SSHLaunch.hopPasswordAccount(imported.id)
        ])
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func browserQueueAndConflicts() async throws {
        let storage = try client(bucket: "termstead-lab")
        let browser = FileBrowser(connection: nil)
        browser.clientOverride = storage
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { browser.stop(); try? FileManager.default.removeItem(at: temp) }
        let folder = "/queue-" + UUID().uuidString
        try await storage.makeDirectory(folder)
        await browser.load(folder)
        #expect(browser.canUpload)
        let local = temp.appendingPathComponent("note.txt")
        try Data("file".utf8).write(to: local)
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw SFTPError.failed("Timed out waiting for the queue: \(browser.activities)")
        }
        browser.upload([local])
        try await waitFor { browser.files.count == 1 }
        browser.makeDirectory(named: "note.txt")
        guard case .failed = browser.activities.last?.state else {
            Issue.record("Creating a folder over an object should fail.")
            return
        }
        browser.upload([local])
        try await waitFor { browser.transfers.conflict != nil }
        let conflict = try #require(browser.transfers.conflict)
        browser.transfers.resolve(conflict.id, with: .keepBoth, forBatch: false)
        try await waitFor { browser.files.count == 2 }
        browser.downloadsDirectory = temp
        try FileManager.default.removeItem(at: local)
        let first = try #require(browser.files.first { $0.name == "note.txt" })
        browser.download(first)
        try await waitFor { FileManager.default.fileExists(atPath: local.path) }
        #expect(try Data(contentsOf: local) == Data("file".utf8))
        for file in browser.files { try await storage.removeFile(file.path) }
        try await storage.removeDirectory(folder)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func doubleClickOpensACopyAndEachS3WriteNeedsApproval() async throws {
        let storage = try client(bucket: "termstead-lab")
        let browser = FileBrowser(connection: nil)
        browser.clientOverride = storage
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        browser.editDirectory = root.appendingPathComponent("Edits")
        browser.downloadsDirectory = root.appendingPathComponent("Downloads")
        defer { browser.stop(); try? FileManager.default.removeItem(at: root) }
        let name = "edit-\(UUID().uuidString).txt"
        let target = try storage.object("/" + name)
        let headers = ["content-type": "text/plain; charset=utf-8", "x-amz-meta-note": "test"]
        try await storage.send("PUT", target, headers: headers, body: Data("original".utf8))
        await browser.load("/")
        let file = try #require(browser.files.first { $0.name == name })
        var opened: [URL] = []
        browser.openDocument = { opened.append($0) }
        let row = FileDragView()
        row.file = file
        row.browser = browser
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw SFTPError.failed("Timed out waiting for an edit: \(browser.activities)")
        }
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 2, clickCount: 2, pressure: 1))
        row.mouseDown(with: event)
        try await wait { !opened.isEmpty }
        let copy = try #require(opened.first)
        #expect(copy.lastPathComponent == name)
        #expect(copy.deletingLastPathComponent().deletingLastPathComponent().path == browser.editDirectory.path)
        #expect(try Data(contentsOf: copy) == Data("original".utf8))
        #expect(!FileManager.default.fileExists(atPath: browser.downloadsDirectory.path))
        browser.open(file)
        try await wait { opened.count == 2 }
        #expect(opened.last == copy)

        func change(_ text: String) async throws -> FileBrowser.S3Save {
            let previous = browser.pendingS3Save?.id
            try Data(text.utf8).write(to: copy, options: .atomic)
            try await wait { browser.pendingS3Save != nil && browser.pendingS3Save?.id != previous }
            return try #require(browser.pendingS3Save)
        }
        let cancelled = try await change("draft")
        #expect(cancelled.uri == "s3://termstead-lab/" + name)
        browser.resolveS3Save(cancelled, replace: false)
        #expect(browser.pendingS3Save == nil)
        #expect(try await storage.send("GET", target).0 == Data("original".utf8))

        let earlier = try await change("another draft")
        let newer = try await change("approved")
        browser.resolveS3Save(earlier, replace: true)
        #expect(browser.pendingS3Save?.id == newer.id)
        #expect(try await storage.send("GET", target).0 == Data("original".utf8))
        browser.resolveS3Save(newer, replace: true)
        try await wait { browser.files.first(where: { $0.path == file.path })?.eTag != file.eTag }
        let (body, response) = try await storage.send("GET", target)
        #expect(body == Data("approved".utf8))
        #expect(response.value(forHTTPHeaderField: "Content-Type") == headers["content-type"])
        #expect(response.value(forHTTPHeaderField: "x-amz-meta-note") == "test")

        let again = try await change("second edit")
        browser.resolveS3Save(again, replace: true)
        try await wait { browser.files.first(where: { $0.path == file.path })?.size == 11 }
        #expect(try await storage.send("GET", target).0 == Data("second edit".utf8))
        let stale = try await change("my changes")
        try await storage.send("PUT", target, body: Data("external changes".utf8))
        browser.resolveS3Save(stale, replace: true)
        try await wait { browser.activities.contains { activity in
            if case .failed = activity.state { return activity.localURL == copy }
            return false
        } }
        #expect(try await storage.send("GET", target).0 == Data("external changes".utf8))
        browser.stop()
        #expect(try Data(contentsOf: copy) == Data("my changes".utf8))
        try await storage.removeFile(file.path)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func savedTabOpensTheBucketAndRestoresItsFolder() async throws {
        let id = UUID()
        let keychain = KeychainStore(service: "com.pavelkhorenyan.termstead.tests.\(id.uuidString)")
        let account = S3Options.secretAccount(id)
        try #require(keychain.set("example-secret", for: account))
        defer { keychain.delete(account) }
        var session = Session(id: "lab", user: "example", host: "http://127.0.0.1:19091",
                              port: 19091, icon: .cloud, auth: .password)
        session.kind = .s3
        session.persistentID = id
        session.s3Options = S3Options(bucket: "termstead-lab")
        let tab = Connection(sessionID: session.id, title: session.id, address: session.address,
                             keyDescription: "S3", keychain: keychain, kind: .s3, sessionIdentity: id)
        defer { tab.close() }
        tab.initialFileDirectory = "/logs"
        tab.startS3(session)
        for _ in 0..<300 {
            if tab.isLoggedIn || !tab.state.isRunning { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(tab.isLoggedIn)
        #expect(tab.plan == nil)
        #expect(tab.fileBrowser.path == "/logs")
        #expect(!tab.fileBrowser.canFollowTerminal)
        #expect(tab.fileBrowser.transferClient is S3Client)
        let file = try #require(tab.fileBrowser.files.first { $0.name == "access.log" })
        #expect(tab.fileBrowser.s3URI(file) == "s3://termstead-lab/logs/access.log")
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_JUMP"] != nil))
    func jumpReachesPrivateEndpoint() async throws {
        let knownHosts = try #require(ProcessInfo.processInfo.environment["TERMSTEAD_S3_JUMP"])
        let id = UUID()
        let keychain = KeychainStore(service: "com.pavelkhorenyan.termstead.tests.\(id)")
        let account = S3Options.secretAccount(id)
        try #require(keychain.set("example-secret", for: account))
        defer { keychain.delete(account) }
        var session = Session(id: "jump-s3", user: "example", host: "http://127.0.0.1:19992",
                              port: 19992, icon: .cloud, auth: .password)
        session.kind = .s3
        session.persistentID = id
        session.s3Options = S3Options(bucket: "termstead-lab")
        session.jumps = [JumpHost(host: "lab@127.0.0.1:19991")]
        var plan = try SSHLaunch.plan(tunnelFor: session, sessions: [:])
        plan.config = "Host *\n  BatchMode yes\n  StrictHostKeyChecking yes\n  UserKnownHostsFile \"\(knownHosts)\"\n" + plan.config
        let tab = Connection(sessionID: session.id, title: session.id, address: session.address,
                             keyDescription: "S3", keychain: keychain, kind: .s3, sessionIdentity: id)
        defer { tab.close() }
        tab.startS3(session, tunnel: plan)
        for _ in 0..<400 {
            if tab.isLoggedIn || !tab.state.isRunning { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(tab.isLoggedIn, "\(String(describing: tab.state))")
        #expect(tab.fileBrowser.files.contains { $0.name == "logs" })
        let storage = try #require(tab.fileBrowser.transferClient as? S3Client)
        #expect(try await !storage.list("/logs").files.isEmpty)
        tab.close()
        await #expect(throws: (any Error).self) { try await storage.list("/") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func rawBytesAndOverlappingKeys() async throws {
        let storage = try client(bucket: "termstead-lab")
        let folder = "/edge-" + UUID().uuidString
        let data = Data([31,139,8,0,0,0,0,0,0,3,203,72,205,201,201,7,0,134,166,16,54,5,0,0,0])
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let name = folder + "/item"
        try await storage.send("PUT", storage.object(name), headers: ["content-encoding": "gzip"], body: data)
        try await storage.send("PUT", storage.object(name + "/"), body: Data("payload".utf8))
        let items = try await storage.list(folder).files
        #expect(Set(items.map(\.path)) == Set([name, name + "/"]))
        try await storage.download(name, recursive: false, to: temp, as: "data.gz")
        #expect(try Data(contentsOf: temp.appendingPathComponent("data.gz")) == data)
        await #expect(throws: SFTPError.self) { try await storage.removeDirectory(name + "/") }
        let payload = try #require(try await storage.list(name).files.first)
        #expect(payload.size == 7)
        try await storage.download(payload.path, recursive: false, to: temp, as: "payload")
        #expect(try String(contentsOf: temp.appendingPathComponent("payload"), encoding: .utf8) == "payload")
        try await storage.removeFile(payload.path)
        try await storage.removeFile(name)
    }

    @Test func adaptiveSizes() throws {
        let mib: Int64 = 1 << 20
        #expect(try S3Client.partSize(mib) == 16 * mib)
        for size in [160_001 * mib, 1_048_576 * mib, 51_200_000 * mib] {
            let part = try S3Client.partSize(size)
            #expect(part <= 5120 * mib)
            #expect((size + part - 1) / part <= 10_000)
        }
        #expect(throws: SFTPError.self) { try S3Client.partSize(51_200_000 * mib + 1) }
        #expect(S3Signer.copySource(bucket: "sample", key: "t/+/a b%.txt") == "/sample/t/%2B/a%20b%25.txt")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func serverSideOperations() async throws {
        let storage = try client(bucket: "termstead-lab")
        let folder = "/copy-" + UUID().uuidString
        let child = folder + "/original"
        let key = child + "/имя + %.txt"
        let payload = Data("a small object".utf8)
        try await storage.makeDirectory(child)
        try await storage.send("PUT", storage.object(key), body: payload)
        let file = try #require(try await storage.list(child).files.first)
        let copy = folder + "/duplicate"
        try await storage.copy(file, to: copy, move: false)
        #expect(try await storage.send("GET", storage.object(copy)).0 == payload)
        await #expect(throws: SFTPError.self) { try await storage.copy(file, to: copy, move: true) }
        #expect(try await storage.send("GET", storage.object(key)).0 == payload)
        let dir = try #require(try await storage.list(folder).files.first { $0.kind == .directory })
        await #expect(throws: SFTPError.self) { try await storage.copy(dir, to: child + "/nested", move: true) }
        try await storage.rename(child, to: folder + "/new")
        #expect(try await storage.list(child).files.isEmpty)
        let moved = try #require(try await storage.list(folder + "/new").files.first)
        #expect(try await storage.send("GET", storage.object(moved.path)).0 == payload)
        try await storage.removeFile(moved.path)
        try await storage.removeDirectory(folder + "/new")
        try await storage.removeFile(copy)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_FAULTS"] == "1"), arguments: [false, true])
    func retryContinuesBothDirections(manual: Bool) async throws {
        // The loopback relay rejects a repeat of part 1 in either direction.
        let storage = S3Client(signer: try S3Signer(endpoint: "http://127.0.0.1:19093",
            options: S3Options(bucket: "termstead-lab"), accessKey: "example", secret: "example-secret"))
        let browser = FileBrowser(connection: nil)
        browser.clientOverride = storage
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { browser.stop(); try? FileManager.default.removeItem(at: temp) }
        let folder = (manual ? "/resume-manual-" : "/resume-auto-") + UUID().uuidString
        let name = "large.bin"
        let url = temp.appendingPathComponent(name)
        let data = Data(repeating: 65, count: 16 * 1024 * 1024) + Data(repeating: 42, count: 34567)
        try data.write(to: url)
        try await storage.makeDirectory(folder)
        await browser.load(folder)

        func retryAfterFailure() async throws {
            let item = try #require(browser.activities.last)
            var retried = false
            for _ in 0..<900 {
                try await Task.sleep(for: .milliseconds(20))
                guard let activity = browser.activities.first(where: { $0.id == item.id }) else { break }
                switch activity.state {
                case .failed(let reason):
                    try #require(manual && !retried && reason.contains("503"), "\(reason)")
                    retried = true
                    browser.transfers.retry([item.id])
                case .done:
                    #expect(retried == manual)
                    return
                default: break
                }
            }
            throw SFTPError.failed("Timed out waiting for retry.")
        }

        browser.upload([url])
        try await retryAfterFailure()
        let file = try #require(try await storage.list(folder).files.first)
        try FileManager.default.removeItem(at: url)
        browser.downloadsDirectory = temp
        browser.download(file)
        try await retryAfterFailure()
        let identical = try Data(contentsOf: url) == data
        #expect(identical)
        try await storage.removeFile(file.path)
        try await storage.removeDirectory(folder)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func changedObjectCannotBeSplicedIntoPartialFile() async throws {
        let storage = try client(bucket: "termstead-lab")
        let path = "/version-" + UUID().uuidString
        let object = try storage.object(path)
        let (_, first) = try await storage.send("PUT", object, body: Data("first".utf8))
        let tag = try #require(first.value(forHTTPHeaderField: "ETag"))
        let partial = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let saved = Data("fi".utf8)
        try saved.write(to: partial)
        defer { try? FileManager.default.removeItem(at: partial) }
        try await storage.send("PUT", object, body: Data("other".utf8))
        await #expect(throws: SFTPError.self) {
            try await storage.downloadParts(object, size: 5, tag: tag, to: partial, offset: 2, progress: nil)
        }
        #expect(try Data(contentsOf: partial) == saved)
        try await storage.removeFile(path)
    }
}

extension S3Tests {
    @Test func bucketNamesAndLocations() throws {
        for name in ["abc", "media.archive-1", String(repeating: "a", count: 63)] {
            #expect(S3Client.validNewBucket(name))
        }
        for name in ["ab", "Upper", "a..b", "-test", "test-", "a_1", "127.0.0.1", "a/b",
                     "xn--example", "example--x-s3", "тест", String(repeating: "a", count: 64)] {
            #expect(!S3Client.validNewBucket(name))
        }
        #expect(try S3Client.bucketConfiguration(region: "us-east-1").isEmpty)
        #expect(try S3Client.bucketConfiguration(region: "auto").isEmpty)
        let xml = try S3Client.xml(S3Client.bucketConfiguration(region: "eu-west-1"))
        #expect(xml.childValue("LocationConstraint") == "eu-west-1")
        #expect(throws: SFTPError.self) { try S3Client.bucketConfiguration(region: "<region>") }
    }

    @Test func recursiveListingRequiresConsistentPages() throws {
        func parse(_ fields: String) throws -> String? {
            let body = "<ListBucketResult>" + fields + """
                <Contents><Key>logs/test</Key><Size>1</Size><ETag>abc</ETag></Contents>
                </ListBucketResult>
                """
            return try S3Client.folderPage(Data(body.utf8), bucket: "media", prefix: "logs/").next
        }
        let more = "<IsTruncated>true</IsTruncated>"
        let last = "<IsTruncated>false</IsTruncated>"
        let token = "<NextContinuationToken>abc+/=</NextContinuationToken>"
        #expect(try parse(more + token) == "abc+/=")
        #expect(try parse(last + "<KeyCount>1</KeyCount>") == nil)
        for incomplete in ["", more, last + token, last + "<KeyCount>2</KeyCount>"] {
            #expect(throws: SFTPError.self) { try parse(incomplete) }
        }
    }

    @Test func objectPropertiesUseAvailableHeaders() throws {
        let response = try #require(HTTPURLResponse(url: URL(fileURLWithPath: "/"), statusCode: 200,
            httpVersion: nil, headerFields: ["X-Amz-Version-Id": "v1", "X-Amz-Meta-Author": "Alex",
                                           "x-amz-request-id": "hidden", "X-Amz-Server-Side-Encryption": "aws:kms"]))
        let details = S3Client.Properties(response: response, aws: false)
        #expect(details.versionID == "v1")
        #expect(details.encryption == "aws:kms")
        #expect(details.metadata == ["author": "Alex"])
        #expect(details.storageClass == nil)
        #expect(details.contentType == nil)
        #expect(S3Client.Properties(response: response, aws: true).storageClass == "STANDARD")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func createBucketAndInspectObject() async throws {
        let all = try client()
        let name = "termstead-test-" + UUID().uuidString.lowercased()
        try await all.createBucket(named: name, region: "us-east-1")
        let root = try await all.list("/")
        #expect(root.files.contains { $0.name == name })
        await #expect(throws: SFTPError.self) { try await all.createBucket(named: name, region: "us-east-1") }
        let storage = try client(bucket: name)
        await #expect(throws: SFTPError.self) { try await storage.createBucket(named: name, region: "us-east-1") }
        await #expect(throws: SFTPError.self) { try await all.contents(of: all.resolve("/" + name)) }
        try await storage.send("PUT", storage.object("/one"), headers: [
            "content-type": "application/json", "x-amz-meta-project": "lab",
            "x-amz-storage-class": "STANDARD_IA", "x-amz-server-side-encryption": "AES256"
        ], body: Data("{}".utf8))
        let file = try #require(try await storage.list("/").files.first)
        let properties = try await storage.properties(for: file)
        #expect(properties.contentType == "application/json")
        #expect(properties.metadata == ["project": "lab"])
        #expect(properties.encryption == "AES256")
        #expect(properties.storageClass == "STANDARD_IA")
        try await storage.removeFile("/one")
        try await all.send("DELETE", S3Client.Object(bucket: name, key: ""))
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func deletionOnlyTouchesReviewedKeys() async throws {
        let storage = try client(bucket: "termstead-lab")
        let base = "/delete-" + UUID().uuidString
        let browser = FileBrowser(connection: nil)
        browser.clientOverride = storage
        defer { browser.stop() }
        try await storage.makeDirectory(base + "/logs")
        for key in ["/logs", "/logs-old/keep", "/logs/sub/.hidden", "/logs/Архив 100% +.txt", "/extra"] {
            try await storage.send("PUT", storage.object(base + key), body: Data("original".utf8))
        }
        await browser.load(base)
        let folder = try #require(browser.files.first { $0.kind == .directory && $0.name == "logs" })
        let extra = try #require(browser.files.first { $0.name == "extra" })
        let request = S3Deletion(files: [folder, extra], browser: browser)
        await request.prepare(in: browser)
        #expect(request.phase == .review)
        #expect(request.count == 4)
        #expect(request.markers == 1)
        let before = try await storage.contents(of: storage.resolve(folder.path))
        #expect(before.count == 3)
        try await storage.send("PUT", storage.object(base + "/logs/late"), body: Data("new".utf8))
        await request.confirm(in: browser)
        #expect(request.phase == .finished)
        #expect(request.removed == 4)
        let after = try await storage.contents(of: storage.resolve(base))
        let survivors = ["/logs", "/logs-old/keep", "/logs/late"]
        #expect(Set(after.map(\.target.key)) == Set(survivors.map { String(base.dropFirst()) + $0 }))
        for path in survivors { try await storage.removeFile(base + path) }
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func changedObjectStopsDeletion() async throws {
        let storage = try client(bucket: "termstead-lab")
        let base = "/changed-" + UUID().uuidString
        let target = try storage.object(base + "/logs/file")
        try await storage.send("PUT", target, body: Data("old".utf8))
        let browser = FileBrowser(connection: nil)
        browser.clientOverride = storage
        defer { browser.stop() }
        await browser.load(base)
        let folder = try #require(browser.files.first)
        let request = S3Deletion(files: [folder], browser: browser)
        await request.prepare(in: browser)
        #expect(request.phase == .review)
        try await storage.send("PUT", target, body: Data("new".utf8))
        await request.confirm(in: browser)
        guard case .failed = request.phase else { Issue.record("Expected a conflict"); return }
        #expect(request.removed == 0)
        let (body, _) = try await storage.send("GET", target)
        #expect(body == Data("new".utf8))
        try await storage.removeFile(base + "/logs/file")
    }
}

extension S3Tests {
    @Test func boundedRetryPolicy() {
        let read = S3Retry(method: "GET", query: [:], headers: [:])
        let part = S3Retry(method: "PUT", query: ["uploadId": "id", "partNumber": "2"], headers: [:])
        let create = S3Retry(method: "PUT", query: [:], headers: ["if-none-match": "*"])
        for policy in [read, part] {
            #expect(policy.canReplay)
            for status in [408, 429, 500, 502, 503, 504] { #expect(policy.allows(status: status)) }
            for status in [200, 400, 403, 404, 409, 412] { #expect(!policy.allows(status: status)) }
        }
        #expect(!create.canReplay)
        #expect(create.allows(status: 503))
        #expect(!create.allows(status: 504))
        for method in ["POST", "DELETE", "PUT"] {
            let policy = S3Retry(method: method, query: [:], headers: [:])
            #expect(!policy.canReplay)
            #expect(!policy.allows(status: 503))
        }
        #expect(S3Retry.delay(0, retryAfter: "4") == 4)
        #expect(S3Retry.delay(0, retryAfter: "Thu, 01 Jan 1970 00:00:07 GMT",
                              now: Date(timeIntervalSince1970: 0)) == 7)
        #expect(S3Retry.delay(0, retryAfter: "120") == nil)
        #expect(S3Retry.delay(1) != nil)
        #expect(S3Retry.delay(2) == nil)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func deleteUsesTheSelectedFileVersion() async throws {
        let storage = try client(bucket: "termstead-lab")
        let browser = FileBrowser(connection: nil)
        browser.clientOverride = storage
        defer { browser.stop() }
        let folder = "/delete-file-" + UUID().uuidString
        let object = try storage.object(folder + "/report")
        try await storage.send("PUT", object, body: Data("old".utf8))
        await browser.load(folder)
        let selected = try #require(browser.files.first)
        try await storage.send("PUT", object, body: Data("new".utf8))
        browser.delete([selected])
        for _ in 0..<300 {
            if case .failed = browser.activities.first?.state { break }
            if browser.activities.first?.state == .done { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .failed = browser.activities.first?.state else {
            Issue.record("Deletion of a replaced file should fail.")
            return
        }
        let (bytes, _) = try await storage.send("GET", object)
        #expect(bytes == Data("new".utf8))
        let current = try #require(try await storage.list(folder).files.first)
        try await storage.removeUnchanged(storage.storedObject(current))
        #expect(try await storage.list(folder).files.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"),
          arguments: [2, 17 * 1024 * 1024])
    func relayAndRenamePreserveHeaders(size: Int) async throws {
        let storage = try client(bucket: "termstead-lab")
        let second = try client()
        let folder = "/metadata-" + UUID().uuidString
        let object = try storage.object(folder + "/report.json")
        let data = Data(repeating: 32, count: size)
        let headers = ["content-type": "application/json", "x-amz-meta-project": "lab",
                       "cache-control": "private", "x-amz-storage-class": "STANDARD_IA"]
        try await storage.send("PUT", object, headers: headers, body: data)
        let file = try #require(try await storage.list(folder).files.first)
        let transfer = RemoteTransfer(source: storage, target: second, relay: true, move: false,
                                      progress: Progress(totalUnitCount: file.size))
        try await transfer.run(file, to: "/termstead-lab" + folder + "/relay.json")
        try await storage.rename(file.path, to: folder + "/renamed.json")
        for key in ["relay.json", "renamed.json"] {
            let path = folder + "/" + key
            let (bytes, response) = try await storage.send("GET", storage.object(path))
            try await storage.removeFile(path)
            #expect(bytes == data)
            for (name, value) in headers { #expect(response.value(forHTTPHeaderField: name) == value) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func downloadDistinguishesMissingAndEmptyFolders() async throws {
        let storage = try client(bucket: "termstead-lab")
        let folder = "/missing-" + UUID().uuidString
        let key = folder + "/reports/one"
        try await storage.send("PUT", storage.object(key), body: Data("value".utf8))
        let selected = try #require(try await storage.list(folder).files.first)
        try await storage.removeFile(key)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        await #expect(throws: SFTPError.self) {
            try await storage.download(selected.path, recursive: true, to: temp, as: selected.name)
        }
        let local = temp.appendingPathComponent(selected.name)
        #expect(!FileManager.default.fileExists(atPath: local.path))
        try await storage.makeDirectory(selected.path)
        try await storage.download(selected.path, recursive: true, to: temp, as: selected.name)
        #expect(try FileManager.default.contentsOfDirectory(atPath: local.path).isEmpty)
        try await storage.removeDirectory(selected.path)
    }
}

extension S3Tests {
    @Test func directCopyRequiresSameStorageAndIdentity() throws {
        let scoped = try client(bucket: "first")
        let second = try client(bucket: "second")
        #expect(scoped.canCopyDirectly(from: second))
        let different = S3Client(signer: try S3Signer(endpoint: "http://127.0.0.1:19091",
            options: S3Options(), accessKey: "other", secret: "other"))
        #expect(!scoped.canCopyDirectly(from: different))
        let tunnel = S3Client(signer: scoped.signer, route: { _, _ in "test" })
        #expect(!scoped.canCopyDirectly(from: tunnel))
        #expect(tunnel.canCopyDirectly(from: tunnel))
        #expect(S3Signer.copySource(bucket: "first", key: "a b+%", versionID: "a+/=") == "/first/a%20b%2B%25?versionId=a%2B%2F%3D")
    }

    @Test func versionPagesRespectExactKeysAndMarkers() throws {
        let xml = Data("""
        <ListVersionsResult><EncodingType>url</EncodingType><IsTruncated>true</IsTruncated>
        <NextKeyMarker>dir%2Fa%2Bb</NextKeyMarker><NextVersionIdMarker>x+y</NextVersionIdMarker>
        <DeleteMarker><Key>dir%2Fa%2Bb</Key><VersionId>d</VersionId><IsLatest>true</IsLatest>
        <LastModified>2026-01-02T03:04:05Z</LastModified></DeleteMarker>
        <Version><Key>dir%2Fa%2Bb</Key><VersionId>x+y</VersionId><IsLatest>false</IsLatest>
        <LastModified>2026-01-01T03:04:05.000Z</LastModified><ETag>"v"</ETag><Size>1</Size></Version>
        <DeleteMarker><Key>dir%2Fa%2Bb.bak</Key><VersionId>z</VersionId><IsLatest>false</IsLatest>
        <LastModified>2026-01-01T03:04:05Z</LastModified></DeleteMarker></ListVersionsResult>
        """.utf8)
        let file = try S3Client.versionPage(xml, prefix: "dir/a+b", deletedOnly: false)
        #expect(file.entries.map(\.versionID) == ["d", "x+y"])
        #expect(file.next == S3Client.VersionCursor(key: "dir/a+b", version: "x+y"))
        let deleted = try S3Client.versionPage(xml, prefix: "dir/", deletedOnly: true)
        #expect(deleted.entries.map(\.versionID) == ["d"])
        #expect(throws: SFTPError.self) { try S3Client.versionPage(xml, prefix: "other/", deletedOnly: true) }
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMSTEAD_S3_LAB"] == "1"))
    func versionDownloadRestoreAndDeletedObjects() async throws {
        let bucket = "history-" + UUID().uuidString.lowercased()
        let all = try client()
        try await all.createBucket(named: bucket, region: "us-east-1")
        let root = S3Client.Object(bucket: bucket, key: "")
        let storage = try client(bucket: bucket)
        let path = "/config + %.json"
        let target = try storage.object(path)
        // Cross-bucket folder copy with different tab roots and an empty marker.
        let origin = try client(bucket: "termstead-lab")
        let folder = "/" + bucket
        try await origin.makeDirectory(folder + "/empty")
        try await origin.send("PUT", origin.object(folder + "/test"), body: Data("sample".utf8))
        let directory = try #require(try await origin.list("/").files.first { $0.path == folder })
        let copy = RemoteTransfer(source: origin, target: all, relay: false, move: false, progress: Progress(totalUnitCount: 0))
        try await copy.run(directory, to: folder + "/copy")
        #expect(try await storage.list("/copy").files.map(\.name).sorted() == ["empty", "test"])
        let unversioned = try #require(try await storage.versions(at: "/copy/test").entries.first)
        #expect(try storage.versionFile(unversioned, in: "/copy/test").s3VersionID == nil)
        try await storage.removeFile("/copy/test")
        try await storage.removeDirectory("/copy/empty")
        try await origin.removeFile(folder + "/test")
        try await origin.removeDirectory(folder + "/empty")
        let enabled = Data("<VersioningConfiguration><Status>Enabled</Status></VersioningConfiguration>".utf8)
        try await storage.send("PUT", root, query: ["versioning": ""], body: enabled)
        let old = Data(repeating: 42, count: Int(S3Client.downloadBlockSize) + 1)
        try await storage.send("PUT", target, body: old)
        try await storage.send("PUT", target, body: Data("new".utf8))
        let history = try await storage.versions(at: path).entries
        let first = try #require(history.first { !$0.latest })
        let latest = try #require(history.first { $0.latest })
        let browser = FileBrowser(connection: nil)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { browser.stop(); try? FileManager.default.removeItem(at: temp) }
        browser.clientOverride = storage
        browser.downloadsDirectory = temp
        let file = try storage.versionFile(first, in: path)
        browser.download(file)
        for _ in 0..<500 {
            if browser.activities.last?.state == .done { break }
            if case .failed(let reason) = browser.activities.last?.state { throw SFTPError.failed(reason) }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try Data(contentsOf: temp.appendingPathComponent(file.name)) == old)
        try await storage.restore(first, at: path, current: latest)
        let restored = try await storage.versions(at: path).entries
        #expect(restored.count == 3)
        #expect(restored.first(where: \.latest)?.tag == first.tag)
        await #expect(throws: SFTPError.self) { try await storage.restore(first, at: path, current: latest) }
        try await storage.removeFile(path)
        let deleted = try await all.versions(at: "/" + bucket, deletedOnly: true)
        let marker = try #require(deleted.entries.first)
        #expect(marker.deleted)
        #expect(throws: SFTPError.self) { try storage.versionFile(marker, in: path) }
        let prior = try await all.versions(at: "/" + bucket + path).entries
        let saved = try #require(prior.first { $0.id == latest.id })
        try await all.restore(saved, at: "/" + bucket + path, current: marker)
        let (data, _) = try await storage.send("GET", target)
        #expect(data == Data("new".utf8))
        #expect(try await storage.versions(at: "/", deletedOnly: true).entries.isEmpty)
        let final = try await storage.versions(at: path).entries
        #expect(final.count == 5)
        for item in final { try await storage.send("DELETE", target, query: ["versionId": item.versionID]) }
        try await storage.send("DELETE", root)
    }
}

extension S3Tests {
    @Test func anonymousRequestsAreUnsignedAndReadOnly() throws {
        let options = S3Options(bucket: "noaa-goes19", anonymous: true)
        let signer = try S3Signer(endpoint: "https://s3.us-east-1.amazonaws.com", options: options,
                                  accessKey: "", secret: "")
        let request = try signer.request("GET", bucket: options.bucket, key: "", query: ["list-type": "2"])
        #expect(request.url?.host == "noaa-goes19.s3.us-east-1.amazonaws.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "x-amz-security-token") == nil)
        #expect(throws: SFTPError.self) { try signer.request("DELETE", bucket: options.bucket, key: "file") }
        let legacy = try JSONDecoder().decode(S3Options.self, from: Data(#"{"bucket":"old","region":"us-east-1","addressing":"Auto"}"#.utf8))
        #expect(!legacy.isAnonymous)
    }
}
