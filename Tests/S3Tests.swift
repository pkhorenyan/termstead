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
        let group = SessionGroup(id: "group", name: "Test", children: [.session(session.id)])
        let snapshot = SessionSnapshot(tree: [group], sessions: [session], pinnedIDs: [], collapsedGroupIDs: [])
        let document = try SessionArchive.document(snapshot, credentials: [
            .init(sessionID: id, role: "s3Secret", value: "private-key"),
            .init(sessionID: id, role: "s3Token", value: "temporary-token")
        ])
        #expect(throws: (any Error).self) { try SessionArchive.encode(document) }
        let encrypted = try SessionArchive.encode(document, password: "example")
        let contents = try SessionArchive.decode(encrypted, password: "example")
        let result = try SessionTransfer.plan(contents, into: .empty, conflict: .skip)
        #expect(Set(result.secrets.map(\.account)) == [S3Options.secretAccount(id), S3Options.tokenAccount(id)])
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
}
