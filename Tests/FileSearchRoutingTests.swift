import AppKit
import Testing
@testable import Termstead

@MainActor
struct FileSearchRoutingTests {
    private func tab(_ kind: SessionKind) -> Connection {
        Connection(sessionID: nil, title: "Search test", address: "", keyDescription: "", kind: kind)
    }

    private func state() -> AppState {
        let name = "FileSearchRoutingTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let state = AppState(defaults: defaults)
        state.showLocalFiles()
        return state
    }

    @Test func sftpTargetsTheClickedLocalOrRemoteBrowser() async {
        let store = ConnectionStore()
        let connection = tab(.sftp)
        store.add(connection)
        defer { store.closeAll() }
        let state = state()
        await state.localFiles.load(FileManager.default.temporaryDirectory.path)
        state.focusedFileBrowser = state.localFiles
        #expect(state.searchBrowser(in: store) === state.localFiles)
        #expect(state.openContextFind(in: store))
        #expect(state.localFiles.searchFocusRequested)
        #expect(!connection.fileBrowser.searchFocusRequested)
        state.focusedFileBrowser = connection.fileBrowser
        #expect(state.searchBrowser(in: store) === connection.fileBrowser)
    }

    @Test func sshAndLocalTerminalsSearchTheirOwnFocusedArea() async {
        let store = ConnectionStore()
        let connection = tab(.ssh)
        store.add(connection)
        defer { store.closeAll() }
        let state = state()
        connection.fileBrowser.clientOverride = LocalFiles()
        await connection.fileBrowser.load(FileManager.default.temporaryDirectory.path)
        state.focusedFileBrowser = connection.fileBrowser
        #expect(state.openContextFind(in: store))
        #expect(connection.fileBrowser.searchFocusRequested)
        #expect(!state.isFindOpen)
        state.focusedFileBrowser = nil
        #expect(state.openContextFind(in: store))
        #expect(state.isFindOpen)
    }

    @Test func hiddenOrObsoletePanelsDoNotCaptureTerminalSearch() {
        let store = ConnectionStore()
        let connection = tab(.ssh)
        store.add(connection)
        defer { store.closeAll() }
        let state = state()
        state.focusedFileBrowser = state.localFiles
        #expect(state.searchBrowser(in: store) == nil)
        state.focusedFileBrowser = connection.fileBrowser
        state.isSidebarHidden = true
        #expect(state.searchBrowser(in: store) == nil)
        #expect(state.openContextFind(in: store))
        #expect(state.isFindOpen)
    }

    @Test func modalWindowsBlockContextFind() {
        let store = ConnectionStore()
        store.add(tab(.ssh))
        defer { store.closeAll() }
        let state = state()
        state.isAppearanceOpen = true
        #expect(!state.openContextFind(in: store))
        #expect(!state.isFindOpen)
    }

    @Test func optionAndCommandFindAreRecognized() throws {
        for modifiers: NSEvent.ModifierFlags in [.option, .command, [.command, .option]] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
            #expect(PaneSearchInput.InputView.isFindShortcut(event))
        }
        let shifted = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil,
            characters: "F", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        #expect(!PaneSearchInput.InputView.isFindShortcut(shifted))
    }
}
