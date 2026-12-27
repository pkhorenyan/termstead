import Foundation

struct SerialOptions: Codable, Hashable, Sendable {
    static let rates = [1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400]
    var baud = 9600
    var bits = 8
    var parity = "None"
    var stop = 1
    var flow = "None"
    var ending = "CR"

    var valid: Bool {
        Self.rates.contains(baud) && [7, 8].contains(bits) && [1, 2].contains(stop)
            && ["None", "Even", "Odd"].contains(parity)
            && ["None", "RTS/CTS", "XON/XOFF"].contains(flow)
            && ["CR", "LF", "CRLF"].contains(ending)
    }

    static func validPath(_ path: String) -> Bool {
        guard path.hasPrefix("/dev/"), !path.contains("\0") else { return false }
        let name = String(path.dropFirst(5))
        return !name.contains("/") && ((name.hasPrefix("cu.") && name.count > 3)
            || (name.hasPrefix("ttys") && !name.dropFirst(4).isEmpty && name.dropFirst(4).allSatisfy(\.isNumber)))
    }
}
