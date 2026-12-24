import Foundation
import Testing
@testable import Termstead

struct ExternalSessionImportTests {
    private func read(_ file: String, _ text: String, encoding: String.Encoding = .utf8) throws -> SessionArchive.Contents {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(file)
        try text.write(to: url, atomically: true, encoding: encoding)
        return try ExternalSessionImport.read(url)
    }

    @Test func bookmarks() throws {
        let content = try read("sessions.mxtsessions", """
        [Passwords]
        foo=secret
        [Bookmarks]
        SubRep=Prod\\Web
        ImgNum=42
        API=#109#0%api.example%2222%ops%%-1%-1%startup%jump.example%22%admin%0%0%0%key.pem%#MobaFont
        [Bookmarks_1]
        SubRep=Prod\\Files
        API=#140#7%files.example%22%alice#MobaFont
        Desktop=#91#4%win.example%3389%admin#MobaFont
        Screen=#90#5%vnc.example%5900%-1#MobaFont
        FTP=#1#6%example%21%admin
        """)
        #expect(content.snapshot.sessions.map(\.kind) == [.ssh, .sftp, .rdp, .vnc])
        #expect(content.snapshot.sessions.map(\.id) == ["API", "API (2)", "Desktop", "Screen"])
        #expect(content.snapshot.sessions.first?.jumps.first?.host == "jump.example")
        #expect(content.snapshot.tree.first?.children.count == 2)
        #expect(content.needsKey == ["API"])
        #expect(content.credentials.isEmpty)
        #expect(content.unsupportedCount == 1)
        let plan = try SessionTransfer.plan(content, into: .empty, conflict: .skip)
        #expect(plan.added.count == 4)
        #expect(plan.secrets.isEmpty)
        #expect(try SessionTransfer.plan(content, into: plan.snapshot, conflict: .skip).added.isEmpty)
    }

    @Test func xshellFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let child = folder.appendingPathComponent("Servers")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let data = "[CONNECTION]\r\nHost=web.example\r\nPort=2200\r\nProtocol=SSH\r\n[CONNECTION:AUTHENTICATION]\r\nUserName=ops\r\nPassword=hidden"
        try data.write(to: child.appendingPathComponent("Web.xsh"), atomically: true, encoding: .utf16)
        let content = try ExternalSessionImport.read(folder)
        #expect(content.snapshot.tree.first?.name == "Servers")
        #expect(content.snapshot.sessions.first?.user == "ops")
        #expect(content.snapshot.sessions.first?.port == 2200)
        #expect(content.credentials.isEmpty)
    }

    @Test func csvAndRegistry() throws {
        let csv = try read("servers.csv", "Name,Host,Port,Protocol,Folder,Password\r\n\"App, 1\",app.example,,ssh,Ops,hidden\r\nBad,server,65536,ssh,Ops,hidden")
        #expect(csv.snapshot.sessions.first?.id == "App, 1")
        #expect(csv.unsupportedCount == 1)
        #expect(csv.credentials.isEmpty)
        let registry = try read("putty.reg", """
        Windows Registry Editor Version 5.00
        [HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\Web%20server]
        "HostName"="web.example"
        "PortNumber"=dword:000008ae
        "Protocol"="ssh"
        """, encoding: .utf16)
        #expect(registry.snapshot.sessions.first?.port == 2222)
        #expect(registry.snapshot.sessions.first?.id == "Web server")
    }
}
