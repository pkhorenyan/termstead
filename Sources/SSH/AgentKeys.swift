import Foundation

enum AgentKeys: Equatable, Sendable {
    case keys([String])
    case empty
    case unavailable

    static func load() async -> AgentKeys {
        await BlockingWork.wait {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-add")
            process.arguments = ["-l"]
            let output = Pipe()
            process.standardOutput = output
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return .unavailable }

            // A third-party agent can accept the connection and never answer.
            let timeout = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            defer { timeout.cancel() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return parse(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }
    }

    static func parse(status: Int32, output: String) -> AgentKeys {
        // Status 1 also covers failures such as the agent refusing the request.
        if status == 1, output.trimmingCharacters(in: .newlines) == "The agent has no identities." {
            return .empty
        }
        guard status == 0 else { return .unavailable }
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        return lines.isEmpty ? .unavailable : .keys(lines)
    }
}
