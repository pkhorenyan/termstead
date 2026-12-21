import Foundation
import Darwin

/// A short-lived v3 subsystem on the existing SSH master. The batch client
/// needs a local pathname for get/put, so relay bytes over this channel instead.
/// Each instance belongs to one transfer and operations are strictly serial.
final class SFTPStream: @unchecked Sendable {
    private let cancellation = SFTPClient.OperationCancellation()
    private let input = Pipe()
    private let output = Pipe()
    private var sequence: UInt32 = 0
    private var copyAvailable = false
    private static let invalid = SFTPError.failed("Invalid or incomplete SFTP response.")

    private init(_ client: SFTPClient) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: SSHLaunch.executable)
        process.arguments = client.subsystemArguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try cancellation.start(process)
    }

    private func blocking<T: Sendable>(_ action: @Sendable @escaping () throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await BlockingWork.run(action)
        } onCancel: { self.cancellation.cancel() }
    }

    static func connect(_ client: SFTPClient) async throws -> SFTPStream {
        let stream = try await BlockingWork.run { try SFTPStream(client) }
        try await stream.blocking { try stream.handshake() }
        return stream
    }

    deinit {
        try? input.fileHandleForWriting.close()
        cancellation.cancel()
        try? output.fileHandleForReading.close()
    }

    static func supportsCopy(_ client: SFTPClient) async throws -> Bool {
        try await connect(client).copyAvailable
    }

    private func handshake() throws {
        try input.fileHandleForWriting.write(contentsOf: Data([0, 0, 0, 5, 1, 0, 0, 0, 3]))
        var reply = try packet()
        guard try reply.byte() == 2, try reply.number() == 3 else { throw Self.invalid }
        while !reply.isEmpty {
            let name = try reply.field()
            let revision = try reply.field()
            if name == Data("copy-data".utf8), revision == Data("1".utf8) { copyAvailable = true }
        }
    }

    private func readExactly(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let part = try output.fileHandleForReading.read(upToCount: count - data.count),
                  !part.isEmpty else { throw Self.invalid }
            data.append(part)
        }
        return data
    }

    private func packet() throws -> Packet {
        var header = Packet(try readExactly(4))
        let length = Int(try header.number())
        guard (5...1_048_576).contains(length) else { throw Self.invalid }
        return try Packet(readExactly(length))
    }

    private func send(_ type: UInt8, _ body: (inout Packet) -> Void) throws -> UInt32 {
        try cancellation.check()
        sequence &+= 1
        var request = Packet(Data([type]))
        request.put(sequence)
        body(&request)
        var frame = Packet()
        frame.put(request.data)
        try input.fileHandleForWriting.write(contentsOf: frame.data)
        return sequence
    }

    private func receive(_ type: UInt8, pending: inout Set<UInt32>) throws -> (UInt32, Packet) {
        var result = try packet()
        let actual = try result.byte()
        let id = try result.number()
        guard pending.remove(id) != nil else { throw Self.invalid }
        if actual == 101 {
            let status = try result.number()
            guard status == 0 else { throw SFTPError.failed("SFTP request failed (status \(status)).") }
        }
        guard actual == type else { throw Self.invalid }
        return (id, result)
    }

    private func response(_ type: UInt8, id: UInt32) throws -> Packet {
        var pending: Set = [id]
        return try receive(type, pending: &pending).1
    }

    // Refuse links, devices and FIFOs even when the text listing calls them files.
    /// Return the server's modification time when available, at v3 precision.
    func checkRegular(_ path: String, size expectedSize: Int64) async throws -> UInt32? {
        try await blocking { [self] in
            var attributes = try response(105, id: send(7) { $0.put(Data(path.utf8)) })
            let flags = try attributes.number()
            guard flags & 5 == 5 else { throw SFTPError.failed("Cannot verify the SFTP file type and size.") }
            let size = try UInt64(attributes.number()) << 32 | UInt64(attributes.number())
            if flags & 2 != 0 {
                _ = try attributes.number()
                _ = try attributes.number()
            }
            guard try attributes.number() & 0o170000 == 0o100000, size == expectedSize else {
                throw SFTPError.failed("The file changed or is not a regular file.")
            }
            guard flags & 8 != 0 else { return nil }
            _ = try attributes.number() // access time
            return try attributes.number()
        }
    }

    func open(_ path: String, writing: Bool) async throws -> Data {
        try await blocking { [self] in
            let id = try send(3) {
                $0.put(Data(path.utf8))
                $0.put(UInt32(writing ? 2 | 8 | 32 : 1)) // WRITE | CREAT | EXCL, or READ
                $0.put(UInt32(0))
            }
            var result = try response(102, id: id)
            let handle = try result.field()
            guard handle.count <= 256 else { throw Self.invalid }
            return handle
        }
    }

    func close(_ handle: Data) async throws {
        try await blocking { [self] in
            _ = try response(101, id: send(4) { $0.put(handle) })
        }
    }

    func copy(_ file: RemoteFile, to path: String, progress: Progress) async throws {
        guard copyAvailable else { throw SFTPError.failed("The server no longer supports direct copies.") }
        let source = try await open(file.path, writing: false)
        let target = try await open(path, writing: true)
        try await blocking { [self] in
            var position: Int64 = 0
            while position < file.size {
                let length = min(file.size - position, 64 * 1024 * 1024)
                let id = try send(200) {
                    $0.put(Data("copy-data".utf8))
                    $0.put(source)
                    $0.put(UInt64(position))
                    $0.put(UInt64(length))
                    $0.put(target)
                    $0.put(UInt64(position))
                }
                _ = try response(101, id: id)
                position += length
                progress.completedUnitCount = position
            }
        }
        try await close(target)
        try await close(source)
    }

    // Pipeline small groups. Servers may reply out of order or return short reads.
    func read(_ handle: Data, at offset: Int64, count: Int) async throws -> Data {
        try await blocking { [self] in
            var data = Data(count: count)
            var cursor = 0
            while cursor < count {
                var ranges = [UInt32: Range<Int>]()
                while ranges.count < 16, cursor < count {
                    let end = min(count, cursor + 32768)
                    let id = try send(5) {
                        $0.put(handle)
                        $0.put(UInt64(offset) + UInt64(cursor))
                        $0.put(UInt32(end - cursor))
                    }
                    ranges[id] = cursor..<end
                    cursor = end
                }
                var pending = Set(ranges.keys)
                while !pending.isEmpty {
                    var (id, reply) = try receive(103, pending: &pending)
                    let bytes = try reply.field()
                    guard let range = ranges[id], !bytes.isEmpty, bytes.count <= range.count else { throw Self.invalid }
                    let next = range.lowerBound + bytes.count
                    data.replaceSubrange(range.lowerBound..<next, with: bytes)
                    if next < range.upperBound {
                        let retry = try send(5) {
                            $0.put(handle)
                            $0.put(UInt64(offset) + UInt64(next))
                            $0.put(UInt32(range.upperBound - next))
                        }
                        ranges.removeValue(forKey: id)
                        ranges[retry] = next..<range.upperBound
                        pending.insert(retry)
                    }
                }
            }
            return data
        }
    }

    func write(_ data: Data, to handle: Data, at offset: Int64) async throws {
        try await blocking { [self] in
            var cursor = 0
            while cursor < data.count {
                var pending = Set<UInt32>()
                while pending.count < 16, cursor < data.count {
                    let end = min(data.count, cursor + 32768)
                    let id = try send(6) {
                        $0.put(handle)
                        $0.put(UInt64(offset) + UInt64(cursor))
                        $0.put(data.subdata(in: cursor..<end))
                    }
                    pending.insert(id)
                    cursor = end
                }
                while !pending.isEmpty { _ = try receive(101, pending: &pending) }
            }
        }
    }

    private struct Packet {
        var data: Data
        init(_ data: Data = Data()) { self.data = data }
        var isEmpty: Bool { data.isEmpty }

        mutating func byte() throws -> UInt8 {
            guard let value = data.popFirst() else { throw invalid }
            return value
        }

        mutating func number() throws -> UInt32 {
            guard data.count >= 4 else { throw invalid }
            defer { data.removeFirst(4) }
            return data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        }

        mutating func field() throws -> Data {
            let length = Int(try number())
            guard data.count >= length else { throw invalid }
            defer { data.removeFirst(length) }
            return Data(data.prefix(length))
        }

        mutating func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }

        mutating func put(_ value: Data) {
            put(UInt32(value.count))
            data.append(value)
        }
    }
}
