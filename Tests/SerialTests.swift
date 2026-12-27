import Darwin
import Foundation
import Testing
@testable import Termstead

@MainActor
struct SerialTests {
    private func waitFor(_ step: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(6)
        while !condition() {
            try #require(Date() < deadline, "Timed out waiting for \(step)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func savedConsoleExchangesBytesAndReconnects() async throws {
        var master: Int32 = -1
        var slave: Int32 = -1
        try #require(openpty(&master, &slave, nil, nil, nil) == 0)
        defer {
            if master >= 0 { close(master) }
            close(slave)
        }
        // The helper must not keep the simulated device alive after unplugging it.
        try #require(fcntl(master, F_SETFD, FD_CLOEXEC) == 0)
        try #require(fcntl(slave, F_SETFD, FD_CLOEXEC) == 0)
        let path = String(cString: ttyname(slave))
        var session = Session(id: "console", user: "", host: path, port: 22, icon: .router)
        session.kind = .serial
        session.serialOptions = SerialOptions(baud: 115200, ending: "CRLF")
        let saved = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
        #expect(saved.serialOptions == session.serialOptions)
        let store = SessionStore.sample()
        try #require(store.createSession(saved, parentID: "testlab") != nil)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        tabs.connect(sessionID: saved.id, in: store)
        let tab = try #require(tabs.active)
        #expect(!tabs.supportsBroadcastInput(in: tab.pane))
        #expect(tab.address == path)
        func screen() -> String {
            String(decoding: tab.terminalView.getTerminal().getBufferAsData(), as: UTF8.self)
        }
        func prompt(_ text: String) async throws {
            let bytes = Array(text.utf8)
            try #require(write(master, bytes, bytes.count) == bytes.count)
            try await waitFor(text) { screen().contains(text) }
        }
        try await waitFor("raw mode") {
            var mode = termios()
            return tcgetattr(slave, &mode) == 0 && mode.c_lflag & tcflag_t(ICANON) == 0
        }
        try await prompt("Switch>")
        tab.terminalView.send(txt: "show version\r")
        var input = [UInt8](repeating: 0, count: 64)
        var received = Data()
        try await waitFor("outbound bytes") {
            var item = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            if poll(&item, 1, 0) > 0 {
                let count = read(master, &input, input.count)
                if count > 0 { received.append(contentsOf: input.prefix(count)) }
            }
            return received.count >= 14
        }
        #expect(received == Data("show version\r\n".utf8))
        let pid = tab.terminalView.process.shellPid
        try #require(pid > 0)
        try #require(kill(pid, SIGTERM) == 0)
        try await waitFor("disconnect") { !tab.state.isRunning }
        tab.restart()
        try await prompt("ConnectedAgain>")
        close(master)
        master = -1
        try await waitFor("hangup") { !tab.state.isRunning }
    }
}
