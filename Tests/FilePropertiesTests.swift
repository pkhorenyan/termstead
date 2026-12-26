import AppKit
import SwiftUI
import Testing
@testable import Termstead

@MainActor
struct FilePropertiesTests {
    @Test func propertiesFitLongPathsAndMetadata() throws {
        let object = RemoteFile(name: "README.md", path: "/README.md", kind: .file, size: 10,
                                modified: Date(), permissions: "", owner: "", group: "",
                                eTag: #""2004462ba1ae4f33657e78a6d1e015fc""#)
        let folder = RemoteFile(name: "projects", path: "/home/lab/projects", kind: .directory, size: 0,
                                modified: Date(), permissions: "rwxr-sr-x", owner: "lab", group: "developers")
        var long = object
        long.name = String(repeating: "документ-", count: 25) + ".txt"
        long.path = "/" + long.name
        long.eTag = String(repeating: "abcd", count: 16) + "-1024"
        var link = folder
        link.kind = .symlink
        for (index, file) in [object, folder, long, link].enumerated() {
            let theme: Theme = index == 1 || index == 2 ? .daylight : .graphite
            let location = file.eTag == nil ? file.path : "s3://termstead-lab" + file.path
            let sheet = FilePropertiesSheet(file: file, location: location, isBucket: false,
                                            canEdit: true, theme: theme) { _ in }
            let host = NSHostingView(rootView: sheet.environment(\.colorScheme, theme.isDark ? .dark : .light))
            let size = host.fittingSize
            #expect(size.width <= 440)
            #expect(size.height > 150 && size.height < 500)
        }
    }
}
