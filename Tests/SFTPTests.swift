import Foundation
import Testing
@testable import Termstead

struct SFTPListingTests {
    @MainActor
    @Test func nameColumnCanGrowBeyondItsAutomaticWidth() {
        let metadata = Set(FileBrowser.SortField.metadata)
        let initial = FileListColumns(width: 940, requestedMetadata: metadata, preferredWidths: [:])
        let desired = initial[.name] + 70
        #expect(initial.resizeRange(for: .name).contains(Double(desired)))
        let expanded = FileListColumns(width: 940, requestedMetadata: metadata, preferredWidths: [.name: desired])
        #expect(expanded[.name] == desired)
        #expect(expanded.fields == initial.fields)
        #expect(expanded.fields.dropFirst().allSatisfy { expanded[$0] == initial[$0] })
        #expect(abs(expanded.contentWidth - initial.contentWidth - 70) < 0.001)
        #expect(expanded.contentWidth > 940)
    }

    @MainActor
    @Test func detailedColumnsFitBeforeExpandingPreferredWidths() {
        let fields = Set(FileBrowser.SortField.metadata)
        let columns = FileListColumns(width: 440, requestedMetadata: fields,
                                      preferredWidths: [.name: 180, .modified: 160])
        #expect(columns.fields == [.name, .size, .modified, .permissions, .owner, .group])
        #expect(columns[.permissions] >= 68)
        #expect(columns[.owner] >= 44 && columns[.group] >= 44)
        #expect(columns[.name] == 180)
        #expect(columns.contentWidth > 440)
    }

    @MainActor
    @Test func detailedColumnWidthsPreserveManualSizes() {
        let fields = Set(FileBrowser.SortField.metadata)
        let automatic = FileListColumns(width: 940, requestedMetadata: fields, preferredWidths: [:])
        let custom = FileListColumns(width: 940, requestedMetadata: fields,
                                     preferredWidths: [.size: 140, .name: 180, .group: 125])
        #expect(custom.fields == automatic.fields)
        #expect(custom[.name] == 180)
        #expect(custom[.size] == 140)
        #expect(custom[.group] == 125)
        let narrow = FileListColumns(width: 240, requestedMetadata: fields,
                                     preferredWidths: [.size: 140, .name: 180, .group: 125])
        #expect(narrow.fields == [.name, .size, .modified])
        #expect(narrow[.name] == 180 && narrow[.size] == 140)
        #expect(narrow.contentWidth > 240)
        #expect(narrow.resizeRange(for: .size).contains(Double(narrow[.size])))
    }

    @MainActor
    @Test func horizontalScrollingKeepsSelectedColumnsAndTheirWidthsInANarrowPanel() {
        let preferred: [FileBrowser.SortField: CGFloat] = [.name: 500, .owner: 125]
        let columns = FileListColumns(width: 240, requestedMetadata: [.permissions, .owner],
                                      preferredWidths: preferred, scrollsHorizontally: true)
        #expect(columns.fields == [.name, .size, .modified, .permissions, .owner])
        #expect(columns[.name] == 500)
        #expect(columns[.owner] == 125)
        #expect(columns.contentWidth > 240)
        #expect(columns.resizeRange(for: .owner).contains(150))

        let wide = FileListColumns(width: 940, requestedMetadata: [.owner],
                                   preferredWidths: [:], scrollsHorizontally: true)
        #expect(abs(wide.contentWidth - (940 - SlimScroller.lane)) < 0.001)
    }

    @MainActor
    @Test func narrowingThePanelKeepsAnExpandedNameDividerReachable() {
        let preferred: [FileBrowser.SortField: CGFloat] = [.name: 500]
        let narrow = FileListColumns(width: 440, requestedMetadata: [], preferredWidths: preferred)
        let wide = FileListColumns(width: 720, requestedMetadata: [], preferredWidths: preferred)
        #expect(narrow[.name] + FileListColumns.inset + FileListColumns.spacing / 2
                + SidebarResizeHandle.grabWidth + SlimScroller.lane <= 440)
        #expect(wide[.name] == 500)
    }

    /// What `sftp -b` prints for `cd`, `pwd` and `ls -la`, as captured from macOS's sftp.
    private let output = """
    sftp> cd "/srv/data"
    sftp> pwd
    Remote working directory: /srv/data
    sftp> ls -la
    drwxr-xr-x    ? deploy   wheel         224 Sep 29 08:21 .
    drwxr-xr-x    ? deploy   wheel         416 Sep 29 08:21 ..
    -rw-r--r--    ? deploy   wheel           3 Sep 29 08:20 a file.txt
    lrwxr-xr-x    ? deploy   wheel          10 Sep 29 08:20 link
    -rw-r--r--    1 root     root      1048576 Mar  2  2024 old.tar
    drwx------    2 deploy   staff          64 Sep 29 08:20 .ssh
    -rw-r--r--    ? deploy   wheel           0 Sep 29 08:21   two leading spaces
    """

    @Test func parsesEntriesAndSkipsTheRest() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 29, hour: 12)))
        let files = SFTPListing.parse(output, in: "/srv/data", now: now)
        #expect(files.map(\.name) == ["a file.txt", "link", "old.tar", ".ssh", "  two leading spaces"])

        let file = files[0]
        #expect(file.path == "/srv/data/a file.txt")
        #expect(file.kind == .file)
        #expect(file.size == 3)
        #expect(file.permissions == "rw-r--r--")
        #expect(file.owner == "deploy")
        #expect(file.group == "wheel")

        #expect(files[1].kind == .symlink)
        #expect(files[3].kind == .directory)
        #expect(files[3].isHidden)

        let calendar = Calendar.current
        let recent = try #require(file.modified)
        #expect(calendar.dateComponents([.year, .month, .day, .hour, .minute], from: recent)
                == DateComponents(year: 2026, month: 9, day: 29, hour: 8, minute: 20))
        let old = try #require(files[2].modified)
        #expect(calendar.dateComponents([.year, .month, .day], from: old)
                == DateComponents(year: 2024, month: 3, day: 2))
    }

    @MainActor
    @Test func sortsFileMetadataAndKeepsMissingValuesLast() throws {
        let files = SFTPListing.parse(output, in: "/srv/data")
        var unknown = try #require(files.first)
        unknown.name = "unknown"
        unknown.path = "/srv/data/unknown"
        unknown.owner = ""
        unknown.group = ""
        unknown.permissions = ""

        let entries = files + [unknown]
        #expect(FileBrowser.sortedForDisplay(entries, showHidden: false, by: .owner).map(\.name)
                == ["  two leading spaces", "a file.txt", "link", "old.tar", "unknown"])
        #expect(FileBrowser.sortedForDisplay(entries, showHidden: false, by: .group, ascending: false).map(\.name)
                == ["  two leading spaces", "a file.txt", "link", "old.tar", "unknown"])
        #expect(FileBrowser.sortedForDisplay(entries, showHidden: false, by: .permissions, ascending: false).map(\.name)
                == ["link", "  two leading spaces", "a file.txt", "old.tar", "unknown"])
    }

    /// A date shown without a year that would lie in the future is last year's.
    @Test func yearlessDatesAheadOfTodayAreLastYear() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 10)))
        let file = try #require(SFTPListing.parseLine("-rw-r--r--    1 a b 1 Dec 30 23:10 f", in: "/", now: now))
        #expect(Calendar.current.component(.year, from: try #require(file.modified)) == 2025)
        #expect(file.path == "/f")
    }

    @Test func escapedNamesAreDecoded() {
        #expect(SFTPListing.unescape(#"\320\272\320\270\321\200.txt"#) == "кир.txt")
        #expect(SFTPListing.unescape(#"back\\slash"#) == #"back\slash"#)
        #expect(SFTPListing.unescape("plain") == "plain")
        let line = #"-rw-r--r--    ? lab      lab            24 Sep 29 08:56 \320\272.txt"#
        #expect(SFTPListing.parseLine(line, in: "/h")?.name == "к.txt")
    }

    @Test func quotingKeepsNamesIntact() {
        #expect(SFTPClient.quote("/a b/c") == "\"/a b/c\"")
        #expect(SFTPClient.quote("q\"uote") == "\"q\\\"uote\"")
        #expect(SFTPClient.quote("back\\slash") == "\"back\\\\slash\"")
        // Literal inside quotes already; escaping them added a backslash.
        #expect(SFTPClient.quote("*[x]?") == "\"*[x]?\"")
        #expect(SFTPClient.shellQuote("it's") == "'it'\\''s'")
        // Outside the quotes: fish reads these inside them differently from sh.
        #expect(SFTPClient.shellQuote("end\\") == "'end'\\\\''")
    }

    @Test func workingDirectoryAndErrors() throws {
        #expect(try SFTPClient.workingDirectory(in: output) == "/srv/data")
        #expect(throws: SFTPError.self) { try SFTPClient.workingDirectory(in: "nothing") }
        #expect(SFTPClient.error(from: "Control socket connect(/tmp/cm): No such file or directory\n") == .notReady)
        #expect(SFTPClient.error(from: "sftp> ls\nCan't ls: \"/x\" not found\n") == .failed("Can't ls: \"/x\" not found"))
    }

    @Test func remotePaths() {
        #expect(RemotePath.join("/", "etc") == "/etc")
        #expect(RemotePath.join("/etc", "nginx") == "/etc/nginx")
        #expect(RemotePath.parent(of: "/etc/nginx") == "/etc")
        #expect(RemotePath.parent(of: "/etc") == "/")
        #expect(RemotePath.parent(of: "/") == "/")
        #expect(RemotePath.name(of: "/etc/nginx/") == "nginx")
    }

    @MainActor
    @Test func namesAndFreeNames() throws {
        #expect(FileBrowser.validName("  logs ") == "logs")
        #expect(FileBrowser.validName("a/b") == nil)
        #expect(FileBrowser.validName("..") == nil)
        #expect(FileBrowser.validName("") == nil)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sb-free-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(FileBrowser.freeName("app.log", in: folder) == "app.log")
        FileManager.default.createFile(atPath: folder.appendingPathComponent("app.log").path, contents: nil)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("app 2.log").path, contents: nil)
        #expect(FileBrowser.freeName("app.log", in: folder) == "app 3.log")
        FileManager.default.createFile(atPath: folder.appendingPathComponent("Makefile").path, contents: nil)
        #expect(FileBrowser.freeName("Makefile", in: folder) == "Makefile 2")
    }

    @MainActor
    @Test func foldersSortFirstAndHiddenFilesAreOptional() {
        let browser = FileBrowser(connection: nil)
        #expect(browser.visibleFiles.isEmpty)

        func file(_ name: String, _ kind: RemoteFile.Kind = .file) -> RemoteFile {
            RemoteFile(name: name, path: "/h/" + name, kind: kind, size: 1, modified: nil,
                       permissions: "rw-r--r--", owner: "u", group: "g")
        }
        let files = [file("b10.log"), file("logs", .directory), file(".env"), file("b9.log"),
                     file(".cache", .directory), file("a.txt")]
        #expect(FileBrowser.sortedForDisplay(files, showHidden: false).map(\.name)
                == ["logs", "a.txt", "b9.log", "b10.log"])
        #expect(FileBrowser.sortedForDisplay(files, showHidden: true).map(\.name)
                == [".cache", "logs", ".env", "a.txt", "b9.log", "b10.log"])

        // What each render used to pay, twice, before the result was stored.
        let big = (0..<10_000).map { file("file-\($0).log") }.shuffled()
        let start = Date()
        _ = FileBrowser.sortedForDisplay(big, showHidden: false)
        print("SFTP_SORT_MS \(Int(Date().timeIntervalSince(start) * 1000)) for 10,000 files")
    }

    /// The terminal's ssh is the master; the arguments must say so.
    @Test func terminalArgumentsShareTheConnection() throws {
        let plan = try SSHLaunch.plan(forAddress: "deploy@web")
        let arguments = plan.arguments(configPath: "/tmp/c", controlPath: "/tmp/sb-1/cm")
        #expect(arguments == ["-F", "/tmp/c", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=2", "-o", "ClearAllForwardings=yes",
                              "-o", "ControlMaster=auto", "-o", "ControlPath=/tmp/sb-1/cm",
                              "-o", "ControlPersist=no", plan.target.alias])
    }
}
