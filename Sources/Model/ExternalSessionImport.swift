import Foundation

/// Only connection settings cross this boundary. In particular, never import
/// passwords, startup commands, proxy commands or paths to Windows key files.
struct ExternalSessionImport {
    private var snapshot = SessionSnapshot.empty
    private var names = Set<String>()
    private var skipped = 0
    private var needsKey = Set<String>()
    private var source: String
    private var totalBytes = 0
    private var folderCount = 0

    private init(source: String) {
        self.source = source
    }

    static func read(_ url: URL) throws -> SessionArchive.Contents {
        let directory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let ext = url.pathExtension.lowercased()
        let client: String
        switch directory ? "folder" : ext {
        case "folder", "xsh": client = "Xshell"
        case "ini", "mxtsessions": client = "MobaXterm"
        case "csv": client = "CSV"
        case "reg": client = "PuTTY"
        default: throw SessionArchive.Problem.invalid("Choose a supported session file or Xshell folder.")
        }
        var reader = Self(source: client)
        if directory {
            try reader.readFolder(url, path: [])
        } else {
            let text = try reader.text(url)
            switch ext {
            case "xsh": try reader.xshell(text, name: url.deletingPathExtension().lastPathComponent, path: [])
            case "csv": try reader.csv(text)
            case "reg": try reader.putty(text)
            default: try reader.moba(text)
            }
        }
        guard !reader.snapshot.sessions.isEmpty || reader.skipped > 0 else {
            throw SessionArchive.Problem.invalid("No \(client) sessions were found.")
        }
        // A literal gateway must not silently become a link to a bookmark
        // with the same display name when the transfer plan resolves references.
        let names = reader.names
        let conflicts = reader.snapshot.sessions.filter { session in
            session.jumps.contains { names.contains($0.host) }
        }
        let excluded = Set(conflicts.map(\.id))
        if !excluded.isEmpty {
            reader.snapshot.sessions.removeAll { excluded.contains($0.id) }
            reader.snapshot.tree = reader.snapshot.tree.compactMap { Self.excluding(excluded, from: $0) }
            reader.needsKey.subtract(excluded)
            reader.skipped += excluded.count
        }
        var result = try SessionArchive.contents(SessionArchive.document(reader.snapshot))
        result.externalSource = client
        result.unsupportedCount = reader.skipped
        result.needsKey = reader.needsKey
        return result
    }

    private static func excluding(_ names: Set<String>, from group: SessionGroup) -> SessionGroup? {
        var copy = group
        copy.children = group.children.compactMap { node in
            switch node {
            case .session(let id): return names.contains(id) ? nil : node
            case .group(let child): return excluding(names, from: child).map(TreeNode.group)
            }
        }
        return copy.children.isEmpty ? nil : copy
    }

    private mutating func text(_ url: URL) throws -> String {
        let data = try SessionArchive.read(from: url)
        totalBytes += data.count
        guard totalBytes <= SessionArchive.maxFileSize else {
            throw SessionArchive.Problem.invalid("The session files exceed 16 MB in total.")
        }
        let encoding: String.Encoding = data.starts(with: [255, 254]) || data.starts(with: [254, 255])
            ? .utf16 : .utf8
        guard let value = String(data: data, encoding: encoding) ?? String(data: data, encoding: .windowsCP1252),
              !value.contains("\0") else {
            throw SessionArchive.Problem.invalid("Could not read the file encoding.")
        }
        return value.hasPrefix("\u{feff}") ? String(value.dropFirst()) : value
    }

    private mutating func readFolder(_ url: URL, path: [String]) throws {
        folderCount += 1
        guard path.count < 30, folderCount <= 10_000 else {
            throw SessionArchive.Problem.invalid("Too many nested folders.")
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            let info = try file.resourceValues(forKeys: Set(keys))
            if info.isSymbolicLink == true { continue }
            if info.isDirectory == true {
                try readFolder(file, path: path + [file.lastPathComponent])
            } else if file.pathExtension.lowercased() == "xsh" {
                try xshell(text(file), name: file.deletingPathExtension().lastPathComponent, path: path)
            }
        }
    }

    private static func folders(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
    }

    private static func port(_ value: String, default fallback: Int) -> Int? {
        guard !value.isEmpty else { return fallback }
        guard let number = Int(value), (1...65535).contains(number) else { return nil }
        return number
    }

    private mutating func add(name: String, kind: SessionKind?, host: String, user: String,
                              port: String, path: [String], key: Bool = false, jumps: [JumpHost] = []) throws {
        guard snapshot.sessions.count + skipped < 10_000, path.count < 32 else {
            throw SessionArchive.Problem.invalid("Too many sessions or nested folders.")
        }
        guard let kind, kind != .s3, let number = Self.port(port, default: kind.defaultPort),
              (try? SSHLaunch.validate(host, field: "host")) != nil,
              !host.contains("@"), !host.contains("/"),
              !kind.usesSSHAuthentication || user.isEmpty || (try? SSHLaunch.validate(user, field: "user")) != nil,
              !name.contains(where: \.isNewline) else {
            skipped += 1
            return
        }
        let base = name.isEmpty ? host : name
        var id = base
        var suffix = 2
        while !names.insert(id).inserted {
            id = "\(base) (\(suffix))"
            suffix += 1
        }
        var session = Session(id: id, user: user, host: host, port: number, icon: kind.defaultIcon,
                              auth: .key, keyPath: "", jumps: jumps, persistentID: UUID())
        session.kind = kind
        if key { needsKey.insert(id) }
        snapshot.sessions.append(session)
        let folders = path.isEmpty ? [source] : path
        let root = folders[0]
        if !snapshot.tree.contains(where: { $0.name == root }) {
            snapshot.tree.append(SessionGroup(id: UUID().uuidString, name: root, children: []))
        }
        let index = snapshot.tree.firstIndex { $0.name == root }!
        Self.insert(id, into: &snapshot.tree[index], path: folders.dropFirst())
    }

    private static func insert(_ id: String, into group: inout SessionGroup, path: ArraySlice<String>) {
        guard let name = path.first else {
            group.children.append(.session(id))
            return
        }
        let index = group.children.firstIndex {
            if case .group(let child) = $0 { return child.name == name }
            return false
        } ?? group.children.count
        if index == group.children.count {
            group.children.append(.group(SessionGroup(id: UUID().uuidString, name: name, children: [])))
        }
        guard case .group(var child) = group.children[index] else { return }
        insert(id, into: &child, path: path.dropFirst())
        group.children[index] = .group(child)
    }

    private static func pair(_ line: String) -> (String, String)? {
        guard let index = line.firstIndex(of: "=") else { return nil }
        return (line[..<index].trimmingCharacters(in: .whitespaces),
                line[line.index(after: index)...].trimmingCharacters(in: .whitespaces))
    }

    private mutating func xshell(_ text: String, name: String, path: [String]) throws {
        var section = ""
        var fields: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { section = line.lowercased() }
            guard let (key, value) = Self.pair(line) else { continue }
            let field = key.lowercased()
            if section == "[connection]" && ["host", "port", "protocol", "username"].contains(field)
                || section == "[connection:authentication]" && ["username", "userkey"].contains(field) {
                fields[field] = value
            }
        }
        let kind = SessionKind(rawValue: fields["protocol"]?.lowercased() ?? "ssh")
        try add(name: name, kind: kind, host: fields["host"] ?? "", user: fields["username"] ?? "",
                port: fields["port"] ?? "", path: path, key: !(fields["userkey"] ?? "").isEmpty)
    }

    private mutating func moba(_ text: String) throws {
        var bookmarks = false
        var path: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                bookmarks = line.lowercased().hasPrefix("[bookmarks")
                path = []
            }
            guard bookmarks, let (name, value) = Self.pair(line) else { continue }
            if name.lowercased() == "subrep" { path = Self.folders(value); continue }
            if name.lowercased() == "imgnum" { continue }
            let parts = value.components(separatedBy: "#")
            guard parts.count >= 3 else { skipped += 1; continue }
            let fields = parts[2].components(separatedBy: "%")
            func field(_ index: Int) -> String { index < fields.count ? fields[index] : "" }
            let kind: SessionKind
            let gateway: Int?
            let gatewayKey: Int
            let proxy: Int?
            switch field(0) {
            case "0": kind = .ssh; gateway = 8; gatewayKey = 15; proxy = 19
            case "1": kind = .telnet; gateway = nil; gatewayKey = 0; proxy = nil
            case "4": kind = .rdp; gateway = 13; gatewayKey = 18; proxy = nil
            case "5": kind = .vnc; gateway = 5; gatewayKey = 8; proxy = 13
            case "7": kind = .sftp; gateway = nil; gatewayKey = 0; proxy = 10
            default: skipped += 1; continue
            }
            if let proxy, !["", "0"].contains(field(proxy)) { skipped += 1; continue }
            if kind == .rdp && !field(20).isEmpty { skipped += 1; continue }
            var user = kind == .vnc || kind == .telnet ? "" : field(3)
            if user == "<default>" { user = "" }
            var key = kind == .ssh && !field(14).isEmpty || kind == .sftp && !field(9).isEmpty
            var jumps: [JumpHost] = []
            if let gateway, !field(gateway).isEmpty {
                let hosts = field(gateway).components(separatedBy: "__PIPE__")
                let ports = field(gateway + 1).components(separatedBy: "__PIPE__")
                let users = field(gateway + 2).components(separatedBy: "__PIPE__")
                let keys = field(gatewayKey)
                key = key || !keys.replacingOccurrences(of: "__PIPE__", with: "").isEmpty
                guard hosts.count <= 32, ports.count == hosts.count, users.count == hosts.count else {
                    skipped += 1
                    continue
                }
                for index in hosts.indices {
                    guard let port = Self.port(ports[index], default: 22),
                          (try? SSHLaunch.validate(hosts[index], field: "gateway")) != nil,
                          users[index].isEmpty || (try? SSHLaunch.validate(users[index], field: "user")) != nil else { break }
                    jumps.append(JumpHost(host: hosts[index], user: users[index], port: port, auth: .key, keyPath: ""))
                }
                guard jumps.count == hosts.count else { skipped += 1; continue }
            }
            try add(name: name, kind: kind, host: field(1), user: user, port: field(2), path: path, key: key, jumps: jumps)
        }
    }

    private mutating func putty(_ text: String) throws {
        let prefix = "[hkey_current_user\\software\\simontatham\\putty\\sessions\\"
        var name = ""
        var fields: [String: String] = [:]
        func finish() throws {
            guard !name.isEmpty, name != "Default Settings" else { return }
            let kind = SessionKind(rawValue: fields["protocol"]?.lowercased() ?? "ssh")
            let port = fields["portnumber"] ?? ""
            let number = port.hasPrefix("dword:") ? Int(port.dropFirst(6), radix: 16).map(String.init) ?? "invalid" : port
            try add(name: name, kind: fields["proxymethod"] == nil || fields["proxymethod"] == "dword:00000000" ? kind : nil,
                    host: fields["hostname"] ?? "", user: fields["username"] ?? "", port: number,
                    path: [], key: !(fields["publickeyfile"] ?? "").isEmpty)
        }
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("[") {
                try finish()
                fields = [:]
                name = ""
                if line.lowercased().hasPrefix(prefix), line.hasSuffix("]") {
                    let encoded = String(line.dropFirst(prefix.count).dropLast())
                    name = encoded.removingPercentEncoding ?? encoded
                }
            } else if !name.isEmpty, let (field, value) = Self.pair(line) {
                let key = field.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
                if ["hostname", "username", "portnumber", "protocol", "publickeyfile", "proxymethod"].contains(key) {
                    fields[key] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
        }
        try finish()
    }
}

extension ExternalSessionImport {
    private mutating func csv(_ text: String) throws {
        let header = text.prefix { !$0.isNewline }
        let separator: Character = header.contains(",") ? "," : header.contains(";") ? ";" : "\t"
        var columns: [String: Int] = [:]
        var row: [String] = []
        var value = ""
        var quoted = false
        var characters = text.makeIterator()
        var next = characters.next()
        while let character = next {
            next = characters.next()
            if character == "\"" {
                if quoted && next == "\"" {
                    value.append(character)
                    next = characters.next()
                } else {
                    quoted.toggle()
                }
            } else if !quoted && (character == separator || character.isNewline) {
                row.append(value)
                value = ""
                if character.isNewline {
                    try csvRow(row, columns: &columns)
                    row.removeAll(keepingCapacity: true)
                }
            } else {
                value.append(character)
            }
        }
        guard !quoted else { throw SessionArchive.Problem.invalid("Unclosed quotation mark in CSV.") }
        row.append(value)
        try csvRow(row, columns: &columns)
    }

    private mutating func csvRow(_ row: [String], columns: inout [String: Int]) throws {
        guard row.contains(where: { !$0.isEmpty }) else { return }
        if columns.isEmpty {
            for (index, value) in row.enumerated() {
                let key = value.lowercased().filter { $0.isLetter || $0.isNumber }
                columns[key] = index
            }
            guard ["host", "hostname", "address", "ip"].contains(where: { columns[$0] != nil }) else {
                throw SessionArchive.Problem.invalid("CSV needs a Host column. Optional columns include Name, Protocol, Port, User and Folder.")
            }
            return
        }
        func field(_ keys: String...) -> String {
            for key in keys {
                if let index = columns[key], index < row.count {
                    return row[index].trimmingCharacters(in: .whitespaces)
                }
            }
            return ""
        }
        let type = field("protocol", "type", "kind").lowercased()
        try add(name: field("name", "label", "sessionname"),
                kind: SessionKind(rawValue: type.isEmpty ? "ssh" : type),
                host: field("host", "hostname", "address", "ip"), user: field("user", "username", "login"),
                port: field("port"), path: Self.folders(field("folder", "group", "path")),
                key: !field("keyfile", "privatekey", "identityfile").isEmpty)
    }
}
