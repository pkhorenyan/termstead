import AppKit
import Testing
@testable import Termstead

@MainActor
@Suite(.serialized)
struct SessionTransferFormTests {
    @Test func transferExtensionAndBusyWindowGuardAreAvailable() {
        #expect(SessionTransferSheet.fileType.preferredFilenameExtension == "trstdsessions")
        #expect(SessionTransferSheet.legacyFileType.preferredFilenameExtension == "termstead")
        #expect(SessionArchive.readableExtensions.contains("tstdsessions"))
        #expect(SessionArchive.readableExtensions.contains("termstead"))
        #expect(SessionArchive.readableExtensions.contains("trstdsessions"))
        let host = FormWindowHost()
        let window = FormWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.isWorking = true
        #expect(!host.windowShouldClose(window))
        window.isWorking = false
        #expect(host.windowShouldClose(window))
    }
}
