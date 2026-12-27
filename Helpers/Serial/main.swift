import Darwin
import Dispatch
import Foundation

func fail(_ message: String) -> Never {
    fputs("\r\nSerial: \(message)\r\n", stderr)
    exit(1)
}

func failure(_ operation: String) -> Never {
    fail("\(operation): \(String(cString: strerror(errno)))")
}

func send(_ bytes: [UInt8], to fd: Int32) {
    bytes.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let count = write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { failure("Write") }
            offset += count
        }
    }
}

// Save & reconnect stops the old helper asynchronously. Give it a short
// window to release the port, without taking it from another application.
func openDevice(_ path: String) -> Int32 {
    let deadline = DispatchTime.now() + .milliseconds(500)
    while true {
        let fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_NOFOLLOW)
        if fd >= 0 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                guard ioctl(fd, TIOCEXCL) == 0 else { failure("Exclusive access") }
                return fd
            }
            let error = errno
            close(fd)
            errno = error
        }
        guard errno == EBUSY || errno == EWOULDBLOCK else { failure(path) }
        guard DispatchTime.now() < deadline else {
            fail("\(path) is in use. Close the other console or app, then press Return.")
        }
        usleep(20_000)
    }
}

func run() {
    let args = CommandLine.arguments
    guard args.count == 3, SerialOptions.validPath(args[1]),
          let options = try? JSONDecoder().decode(SerialOptions.self, from: Data(args[2].utf8)),
          options.valid else { fail("Invalid device or line settings.") }
    let fd = openDevice(args[1])
    var mode = termios()
    guard tcgetattr(fd, &mode) == 0 else { failure("Read settings") }
    cfmakeraw(&mode)
    mode.c_cflag = tcflag_t(CLOCAL | CREAD | (options.bits == 8 ? CS8 : CS7))
    if options.stop == 2 { mode.c_cflag |= tcflag_t(CSTOPB) }
    if options.parity != "None" { mode.c_cflag |= tcflag_t(PARENB) }
    if options.parity == "Odd" { mode.c_cflag |= tcflag_t(PARODD) }
    if options.flow == "RTS/CTS" { mode.c_cflag |= tcflag_t(CRTSCTS) }
    if options.flow == "XON/XOFF" { mode.c_iflag |= tcflag_t(IXON | IXOFF) }
    guard cfsetspeed(&mode, speed_t(options.baud)) == 0, tcsetattr(fd, TCSANOW, &mode) == 0,
          fcntl(fd, F_SETFL, 0) == 0 else { failure("Configure port") }
    signal(SIGUSR1, SIG_IGN)
    let breaks = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .global())
    breaks.setEventHandler {
        if tcsendbreak(fd, 0) != 0 {
            fputs("\r\nSerial: Break failed.\r\n", stderr)
        }
    }
    breaks.resume()
    defer { breaks.cancel() }
    var terminal = termios()
    guard tcgetattr(STDIN_FILENO, &terminal) == 0 else { failure("Terminal") }
    cfmakeraw(&terminal)
    guard tcsetattr(STDIN_FILENO, TCSANOW, &terminal) == 0 else { failure("Terminal") }
    var descriptors = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)]
    var buffer = [UInt8](repeating: 0, count: 8192)
    var previousCR = false
    while true {
        if poll(&descriptors, 2, -1) < 0 {
            if errno == EINTR { continue }
            failure("Poll")
        }
        for item in descriptors where item.revents != 0 {
            if item.revents & Int16(POLLIN) == 0 { return }
            let count = read(item.fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 { failure("Read") }
            if count == 0 { return }
            if item.fd == fd {
                send(Array(buffer.prefix(count)), to: STDOUT_FILENO)
            } else {
                var output: [UInt8] = []
                for byte in buffer.prefix(count) {
                    if byte == 13 || (byte == 10 && previousCR) {
                        if byte == 13 {
                            if options.ending != "LF" { output.append(13) }
                            if options.ending != "CR" { output.append(10) }
                        }
                    } else { output.append(byte) }
                    previousCR = byte == 13
                }
                send(output, to: fd)
            }
        }
    }
}
run()
