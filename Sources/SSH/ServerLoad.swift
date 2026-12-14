import Foundation

/// The figures the status bar shows for the server in front: CPU, memory,
/// mounted file systems and network traffic.
struct ServerLoad: Equatable, Sendable {
    /// Busy share of all CPUs, 0…1. `nil` until two samples are in.
    var cpu: Double?
    var memoryUsed: UInt64
    var memoryTotal: UInt64
    var fileSystems: [MountedFileSystem]
    /// Bytes per second across every interface but loopback; `nil` until two
    /// samples are in.
    var receiveRate: Double?
    var sendRate: Double?
    var loadAverage: [Double]
    var logicalCPUs: Int? = nil
    var uptime: TimeInterval

    var ioWait: Double? = nil
    var swap: SwapUsage? = nil

    struct SwapUsage: Equatable, Sendable {
        var used: UInt64
        var total: UInt64
    }

    var memoryAvailable: UInt64 { memoryTotal - memoryUsed }

    struct Reading: Sendable {
        var time: Date
        var cpu: Double?
        var memory: Double
        var receive: Double?
        var send: Double?
    }

    static let historyDuration: TimeInterval = 60
    static let chartGap: TimeInterval = 7
    typealias ChartSample = (time: Date, value: Double?)

    static func trimHistory(_ history: inout [Reading], endingAt end: Date) {
        let start = end.addingTimeInterval(-historyDuration)
        // Keep one reading before the boundary to interpolate its value.
        if let firstVisible = history.firstIndex(where: { $0.time >= start }), firstVisible > 1 {
            history.removeFirst(firstVisible - 1)
        }
    }

    static func chartSamples(_ samples: [ChartSample], endingAt end: Date) -> [ChartSample] {
        let start = end.addingTimeInterval(-historyDuration)
        guard let firstVisible = samples.firstIndex(where: { $0.time >= start }) else { return [] }
        let visible = samples[firstVisible...]
        guard firstVisible > 0 else { return Array(visible) }
        let before = samples[firstVisible - 1]
        let first = samples[firstVisible]
        let interval = first.time.timeIntervalSince(before.time)
        guard first.time > start, interval > 0, interval < chartGap,
              let beforeValue = before.value, let firstValue = first.value else { return Array(visible) }
        let fraction = start.timeIntervalSince(before.time) / interval
        let boundary = beforeValue + (firstValue - beforeValue) * fraction
        return [(start, boundary)] + visible
    }

    var memoryShare: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }

    /// What a fresh watch cannot know yet — the CPU share and the rates need
    /// a second sample — is carried over from the figures shown before, so
    /// coming back to a tab does not blank them for a few seconds.
    func filling(from earlier: ServerLoad?) -> ServerLoad {
        var load = self
        load.cpu = cpu ?? earlier?.cpu
        load.ioWait = cpu == nil ? earlier?.ioWait : ioWait
        load.receiveRate = receiveRate ?? earlier?.receiveRate
        load.sendRate = sendRate ?? earlier?.sendRate
        return load
    }
}

extension ServerLoad {
    static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }

    /// Binary gigabytes, as Activity Monitor counts memory: one decimal
    /// below 10, none above.
    static func gigabytes(_ bytes: UInt64) -> String {
        let value = Double(bytes) / 1_073_741_824
        return value < 10 ? String(format: "%.1f", value) : String(Int(value.rounded()))
    }

    static func bytes(_ value: UInt64) -> String {
        guard value > 0 else { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .binary)
    }

    /// Decimal units, as network speeds are counted.
    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let value = bytesPerSecond else { return "–" }
        switch value {
        case ..<1_000: return "\(Int(value)) B/s"
        case ..<1_000_000: return "\(Int(value / 1_000)) KB/s"
        case ..<1_000_000_000: return String(format: "%.1f MB/s", value / 1_000_000)
        default: return String(format: "%.1f GB/s", value / 1_000_000_000)
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        let days = minutes / 1_440, hours = minutes % 1_440 / 60
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes % 60) min" }
        return "\(minutes) min"
    }

    /// The tooltip: what there is no room for in the bar itself.
    var details: String {
        var lines: [String] = []
        if loadAverage.count == 3 {
            lines.append("Load average " + loadAverage.map { String(format: "%.2f", $0) }.joined(separator: "  "))
        }
        if uptime > 0 { lines.append("Up \(Self.duration(uptime))") }
        return lines.joined(separator: "\n")
    }
}

struct MountedFileSystem: Equatable, Sendable, Identifiable {
    var path: String
    var used: UInt64
    var available: UInt64
    var percent: Int
    var freeInodes: UInt64? = nil
    var isReadOnly = false

    var id: String { path }
    var isNearlyFull: Bool { !isReadOnly && percent >= 90 }

    var details: String {
        let usedSize = ByteCountFormatter.string(fromByteCount: Int64(clamping: used), countStyle: .binary)
        let freeSize = ByteCountFormatter.string(fromByteCount: Int64(clamping: available), countStyle: .binary)
        return "\(path) · \(usedSize) used · \(freeSize) available"
    }

    static func parseList(_ block: String) -> [Self] {
        var readOnly = Set<String>()
        var mounts: [String: Self] = [:]
        for line in block.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("ro ") {
                readOnly.insert(String(line.dropFirst(3)))
            } else if var mount = parse(String(line)) {
                mount.isReadOnly = readOnly.contains(mount.path)
                mounts[mount.path] = mount
            }
        }
        return mounts.values.sorted { $0.path < $1.path }
    }

    static func parse(_ line: String) -> Self? {
        // stat reports counts in fundamental blocks. Keep the path intact,
        // including spaces. Older samples have no inode counters.
        let hasInodes = line.hasPrefix("v2 ")
        let pathIndex = hasInodes ? 6 : 4
        let payload = hasInodes ? line.dropFirst(3) : line[...]
        let fields = payload.split(separator: " ", maxSplits: pathIndex)
        guard fields.count == pathIndex + 1, let total = UInt64(fields[0]), total > 0,
              let free = UInt64(fields[1]), free <= total,
              let available = Int64(fields[2]), let blockSize = UInt64(fields[3]),
              blockSize > 0, total <= UInt64.max / blockSize, fields[pathIndex].hasPrefix("/") else { return nil }
        var freeInodes: UInt64?
        if hasInodes, let totalInodes = UInt64(fields[4]), totalInodes > 0,
           let remaining = UInt64(fields[5]), remaining <= totalInodes {
            freeInodes = remaining
        }
        let used = total - free
        let availableBlocks = min(UInt64(max(available, 0)), free)
        let usable = used + availableBlocks
        let percent = usable > 0 ? Int((100 * Double(used) / Double(usable)).rounded(.up)) : 0
        return Self(path: String(fields[pathIndex]), used: used * blockSize, available: availableBlocks * blockSize,
                    percent: percent, freeInodes: freeInodes)
    }
}

/// An explicit, in-memory sample launch used to inspect the monitoring layout.
enum ServerLoadPreview {
    static var isRequested: Bool {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        return arguments["sb-route"] as? String == "serverLoadStress" && arguments["sb-store"] == nil
    }

    static let snapshot: ServerLoad = {
        let gib: UInt64 = 1 << 30
        let mounts: [(String, UInt64, UInt64, Int, UInt64)] = [
            ("/", 54, 146, 27, 140_000),
            ("/data", 4_092, 4, 100, 8_100),
            ("/home", 509, 3, 100, 115_000),
            ("/media/backup pool", 8_120, 72, 100, 193_510),
            ("/srv/cache", 256, 0, 100, 0),
            ("/srv/database", 2_044, 4, 100, 2_100),
            ("/var/lib/containers", 1_023, 1, 100, 105),
            ("/var/log", 63, 1, 99, 3_900)
        ]
        return ServerLoad(cpu: 1, memoryUsed: 240 * gib, memoryTotal: 240 * gib,
                          fileSystems: mounts.map { path, used, available, percent, inodes in
                              MountedFileSystem(path: path, used: used * gib, available: available * gib,
                                                percent: percent, freeInodes: inodes)
                          },
                          receiveRate: 3_120_000_000, sendRate: 3_050_000_000,
                          loadAverage: [48.75, 43.20, 39.05], logicalCPUs: 32, uptime: 123 * 86_400,
                          ioWait: 0, swap: .init(used: 0, total: 64 * gib))
    }()

    static let processes = """
       PID   CPU%  COMMAND
      1223  980.0  build-worker
      4187  740.4  postgres
      6072  630.0  indexer
      2650  420.7  java
      3966  310.5  backup
      5083  118.4  compressor
    """

    static let network = ServerNetworkDetails(interfaces: [
        .init(name: "eth0", addresses: ["192.0.2.10"], speedMbps: 25_000, isDefault: true, macAddress: "02:00:00:00:00:10"),
        .init(name: "bond0", addresses: ["198.51.100.10"], speedMbps: 100_000, isDefault: false, macAddress: "02:00:00:00:00:20"),
        .init(name: "br-containers", addresses: ["172.18.0.1"], speedMbps: nil, isDefault: false),
        .init(name: "eth1", addresses: ["198.51.100.11"], speedMbps: 2_500, isDefault: false),
        .init(name: "eth2", addresses: ["198.51.100.12"], speedMbps: 10_000, isDefault: false),
        .init(name: "eth3", addresses: ["198.51.100.13"], speedMbps: 100, isDefault: false),
        .init(name: "storage.240", addresses: ["198.51.100.240"], speedMbps: 40_000, isDefault: false),
        .init(name: "tun0", addresses: ["203.0.113.3"], speedMbps: nil, isDefault: false),
        .init(name: "veth-demo", addresses: [], speedMbps: 10_000, isDefault: false),
        .init(name: "wg0", addresses: ["203.0.113.10"], speedMbps: nil, isDefault: false)
    ])

    static func history(endingAt now: Date) -> [ServerLoad.Reading] {
        let variations = [0.83, 0.91, 0.96, 0.88, 0.98, 1.0, 0.94, 1.0, 1.0, 1.0]
        let step = ServerLoad.historyDuration / Double(variations.count - 1)
        return variations.enumerated().map { index, value in
            .init(time: now.addingTimeInterval(Double(index - (variations.count - 1)) * step),
                  cpu: value, memory: 0.94 + value * 0.06,
                  receive: snapshot.receiveRate.map { $0 * value }, send: snapshot.sendRate.map { $0 * value })
        }
    }
}

struct ServerNetworkDetails: Equatable, Sendable {
    struct Interface: Equatable, Sendable, Identifiable {
        var name: String
        var addresses: [String]
        var speedMbps: UInt64?
        var isDefault: Bool
        var macAddress: String? = nil

        var id: String { name }

        var linkSpeed: String? {
            speedMbps.map { speed in
                if speed < 1_000 { return "\(speed) Mb/s" }
                return (Double(speed) / 1_000).formatted(.number.precision(.fractionLength(0...3))) + " Gb/s"
            }
        }
    }

    var interfaces: [Interface]

    var primaryInterface: Interface? {
        interfaces.first(where: \.isDefault) ?? interfaces.first { !$0.addresses.isEmpty } ?? interfaces.first
    }

    static func parse(_ output: String) -> Self? {
        var interfaces: [String: Interface] = [:]
        var hasReadings = false
        var preferredDevice: String?
        for line in output.split(whereSeparator: \.isNewline) {
            if line == "@interfaces" { hasReadings = true; continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            switch fields.first {
            case "primary" where fields.count == 2:
                preferredDevice = String(fields[1])
            case "link" where fields.count == 5 && !fields[1].isEmpty:
                let name = String(fields[1])
                let speed = UInt64(fields[3]).flatMap { $0 > 0 ? $0 : nil }
                let mac = fields[4]
                let octets = mac.split(separator: ":", omittingEmptySubsequences: false)
                let hasMAC = octets.count == 6 && octets.allSatisfy { $0.count == 2 && UInt8($0, radix: 16) != nil }
                    && mac != "00:00:00:00:00:00"
                interfaces[name] = Interface(name: name, addresses: [], speedMbps: speed, isDefault: fields[2] == "1",
                                             macAddress: hasMAC ? mac.lowercased() : nil)
            case "address" where fields.count == 3 && !fields[2].isEmpty && !fields[2].contains(":"):
                let name = String(fields[1]), address = String(fields[2])
                if let interface = interfaces[name], !interface.addresses.contains(address) {
                    interfaces[name]?.addresses.append(address)
                }
            default:
                break
            }
        }
        guard hasReadings else { return nil }
        let preferred = preferredDevice.flatMap { interfaces[$0]?.isDefault == true ? $0 : nil }
        return Self(interfaces: interfaces.values.sorted {
            if ($0.name == preferred) != ($1.name == preferred) { return $0.name == preferred }
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name < $1.name
        })
    }
}

/// One reading of the counters, from one block of `ServerLoadScript` output.
struct ServerLoadSample: Equatable, Sendable {
    var cpuTotal: UInt64
    var cpuIdle: UInt64
    var memoryTotal: UInt64
    var memoryAvailable: UInt64
    var received: UInt64
    var sent: UInt64
    var fileSystems: [MountedFileSystem]
    var uptime: TimeInterval
    var loadAverage: [Double]
    var logicalCPUs: Int? = nil
    var cpuWait: UInt64? = nil
    var swap: ServerLoad.SwapUsage? = nil

    /// Parses one block, the lines between `@end` markers. `nil` when the
    /// CPU or memory lines are missing — there is nothing worth showing then.
    static func parse(_ block: String) -> ServerLoadSample? {
        var section = ""
        var cpu: [UInt64] = []
        var memory: [String: UInt64] = [:]
        var received: UInt64 = 0, sent: UInt64 = 0
        var fileSystems: [String: MountedFileSystem] = [:]
        var uptime: TimeInterval = 0
        var loadAverage: [Double] = []
        var logicalCPUs: Int?

        for raw in block.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("@") {
                section = line
                continue
            }
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            switch section {
            case "@stat":
                // user nice system idle iowait irq softirq steal; guest time
                // is already counted in user.
                if fields.first == "cpu" {
                    let counters = fields.dropFirst().prefix(8)
                    let values = counters.compactMap(UInt64.init)
                    if values.count == counters.count { cpu = values }
                }
            case "@cores":
                logicalCPUs = fields.first.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            case "@mem":
                if fields.count >= 2, let value = UInt64(fields[1]), value <= UInt64.max / 1024 {
                    memory[fields[0].trimmingCharacters(in: [":"])] = value * 1024
                }
            case "@net":
                // "  eth0: 1234 12 0 0 0 0 0 0 5678 …": received bytes come
                // first after the colon, sent bytes ninth.
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                let counters = line[line.index(after: colon)...].split(whereSeparator: \.isWhitespace)
                guard name != "lo", counters.count >= 9,
                      let rx = UInt64(counters[0]), let tx = UInt64(counters[8]) else { continue }
                received &+= rx
                sent &+= tx
            case "@fs":
                if let fileSystem = MountedFileSystem.parse(line) { fileSystems[fileSystem.path] = fileSystem }
            case "@up":
                if fields.count == 2, let seconds = Double(fields[0]) {
                    uptime = seconds
                } else if fields.count >= 3 {
                    loadAverage = fields.prefix(3).compactMap { Double($0) }
                }
            default:
                break
            }
        }

        guard cpu.count >= 4, let total = memory["MemTotal"], total > 0 else { return nil }
        // MemAvailable came with Linux 3.14; before it, free plus caches is
        // what `free` itself showed.
        let available = memory["MemAvailable"]
            ?? (memory["MemFree"] ?? 0) + (memory["Buffers"] ?? 0) + (memory["Cached"] ?? 0)
        let wait = cpu.count > 4 ? cpu[4] : nil
        let idle = cpu[3] + (wait ?? 0)
        let swap: ServerLoad.SwapUsage?
        if let total = memory["SwapTotal"], let free = memory["SwapFree"], free <= total {
            swap = .init(used: total - free, total: total)
        } else {
            swap = nil
        }
        return ServerLoadSample(cpuTotal: cpu.reduce(0, +), cpuIdle: idle,
                                memoryTotal: total, memoryAvailable: min(available, total),
                                received: received, sent: sent,
                                fileSystems: fileSystems.values.sorted { $0.path < $1.path },
                                uptime: uptime, loadAverage: loadAverage, logicalCPUs: logicalCPUs,
                                cpuWait: wait, swap: swap)
    }

    /// The figures for this sample, with the CPU share and the rates taken
    /// over the time since `previous`.
    func load(since previous: ServerLoadSample?) -> ServerLoad {
        var cpu: Double?
        var ioWait: Double?
        var receiveRate: Double?, sendRate: Double?
        if let previous {
            if cpuTotal > previous.cpuTotal {
                let total = Double(cpuTotal - previous.cpuTotal)
                let idle = Double(cpuIdle >= previous.cpuIdle ? cpuIdle - previous.cpuIdle : 0)
                cpu = min(max((total - idle) / total, 0), 1)
                if let cpuWait, let earlier = previous.cpuWait, cpuWait >= earlier {
                    ioWait = min(Double(cpuWait - earlier) / total, 1)
                }
            }
            // Counters can go back — an interface removed, a wrap — and the
            // rate then means nothing for this one step.
            let elapsed = uptime - previous.uptime
            if elapsed > 0, received >= previous.received, sent >= previous.sent {
                receiveRate = Double(received - previous.received) / elapsed
                sendRate = Double(sent - previous.sent) / elapsed
            }
        }
        return ServerLoad(cpu: cpu, memoryUsed: memoryTotal - memoryAvailable, memoryTotal: memoryTotal,
                          fileSystems: fileSystems,
                          receiveRate: receiveRate, sendRate: sendRate,
                          loadAverage: loadAverage, logicalCPUs: logicalCPUs, uptime: uptime,
                          ioWait: ioWait, swap: swap)
    }
}

/// What runs on the server: a loop printing one block of counters every
/// `interval` seconds. Linux only — it reads /proc — and it says so at once
/// elsewhere. When the tab goes away the next `echo` hits a closed channel
/// and the loop ends with it.
enum ServerLoadScript {
    static let interval = 3
    static let diskInterval = 10
    static let unsupported = "@unsupported"
    static let blockEnd = "@end"

    static let networkText = #"""
    export LC_ALL=C
    command -v ip >/dev/null 2>&1 || exit 0
    default_device() {
      ip "$1" route show default 2>/dev/null | awk '
        $1=="default" {
          dev=""; metric=0
          for(i=2;i<NF;i++) {
            if($i=="dev" && dev=="") dev=$(i+1)
            if($i=="metric") metric=$(i+1)+0
          }
          if(dev!="" && (chosen=="" || metric<best)) { chosen=dev; best=metric }
        }
        END { if(chosen!="") print chosen }
      '
    }
    links=$(ip -o link show up 2>/dev/null) || exit 0
    default4=$(default_device -4)
    default6=$(default_device -6)
    printf '@interfaces\n'
    printf 'primary\t%s\n' "${default4:-$default6}"
    printf '%s\n' "$links" | awk '
      NF>=3 && $3 !~ /LOOPBACK|NO-CARRIER|LOWERLAYERDOWN/ {
        sub(/:$/, "", $2); sub(/@.*/, "", $2); print $2
      }
    ' | while IFS= read -r device; do
      is_default=0
      if [ "$device" = "$default4" ] || [ "$device" = "$default6" ]; then is_default=1; fi
      speed=$(cat "/sys/class/net/$device/speed" 2>/dev/null)
      mac=$(cat "/sys/class/net/$device/address" 2>/dev/null)
      printf 'link\t%s\t%s\t%s\t%s\n' "$device" "$is_default" "$speed" "$mac"
    done
    ip -4 -o addr show scope global 2>/dev/null | awk '
      $3=="inet" {
        sub(/@.*/, "", $2); sub(/\/.*/, "", $4); printf "address\t%s\t%s\n", $2, $4
      }
    '
    """#

    // /proc is available on small Linux hosts that ship BusyBox ps. Sample
    // CPU ticks twice to measure recent usage and match by PID and start time.
    static let processText = #"""
    ticks=$(getconf CLK_TCK 2>/dev/null) || exit 1
    sample() {
      read -r up _ < /proc/uptime || return 1
      echo "$up"
      awk '
        /^[0-9]+ \(/ {
          pid=$1
          comm=$0
          sub(/^[0-9]+ \(/, "", comm)
          sub(/\) [A-Za-z] .*/, "", comm)
          sub(/^.*\) /, "")
          if (NF >= 20 && $20 ~ /^[0-9]+$/)
            print pid, $20, $12+$13, comm
        }
      ' /proc/[0-9]*/stat 2>/dev/null
    }
    {
      sample
      echo @next
      sleep 1
      sample
    } | awk -v ticks="$ticks" '
      NR==1 { first=$1; next }
      $0=="@next" { nextSample=1; next }
      !nextSample { cpu[$1,$2]=$3; next }
      !elapsed { elapsed=$1-first; next }
      ($1,$2) in cpu && elapsed>0 && ticks>0 {
        share=100*($3-cpu[$1,$2])/ticks/elapsed
        if (share<0) next
        pid=$1
        sub(/^[^ ]+ +[^ ]+ +[^ ]+ +/, "")
        printf "%6s %6.1f  %s\n", pid, share, $0
      }
    ' | LC_ALL=C sort -k2,2nr | {
      printf '%6s %6s  %s\n' PID CPU% COMMAND
      head -n 6
    }
    """#

    static var text: String {
        """
        [ -r /proc/stat ] && [ -r /proc/meminfo ] || { echo \(unsupported); exit 0; }
        cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null)
        while :; do
          echo @stat
          read -r l < /proc/stat; echo "$l"
          echo @cores
          echo "$cores"
          echo @mem
          while read -r k v _; do
            case $k in MemTotal:|MemAvailable:|MemFree:|Buffers:|Cached:|SwapTotal:|SwapFree:) echo "$k $v";; esac
          done < /proc/meminfo
          echo @net
          cat /proc/net/dev 2>/dev/null
          echo @up
          cat /proc/uptime /proc/loadavg 2>/dev/null
          echo \(blockEnd)
          sleep \(interval) || exit 0
        done
        """
    }

    static var diskText: String {
        """
        [ -r /proc/mounts ] || exit 0
        # Always include root. Add directory mounts backed by local devices or
        # ZFS datasets, without querying remote or automatic mounts.
        disk_usage() {
          set -- /
          while read -r source target kind options rest; do
            if [ "$target" != / ]; then
              # Ignore immutable images such as Snap packages.
              case "$kind" in nfs|nfs4|cifs|smb3|autofs|squashfs|iso9660|erofs) continue ;; esac
              case "$source:$kind" in /dev/*:*|*:zfs) ;; *) continue ;; esac
            fi
            case "$target" in *'\\012'*) continue ;; esac
            mount=$(printf '%b' "$target")
            [ -d "$mount" ] || continue
            # Keep read-only disks in the table without raising capacity alerts.
            case ",$options," in *,ro,*) printf 'ro %s\\n' "$mount" ;; esac
            [ "$mount" = / ] || set -- "$@" "$mount"
          done < /proc/mounts
          LC_ALL=C stat -f -c 'v2 %b %f %a %S %c %d %n' "$@" 2>/dev/null
        }
        while :; do
          disk_usage
          echo \(blockEnd)
          sleep \(diskInterval) || exit 0
        done
        """
    }
}

/// Runs both samplers over a tab's SSH connection. A stalled disk channel
/// cannot delay the main samples and its old readings eventually expire.
///
/// Channels stay open, rather than running a command every few seconds: each
/// new channel is a line in the server's auth log ("Starting session:
/// command …"), and a poll would have written thousands a day per tab.
@MainActor
final class ServerLoadWatch {
    private var process: Process?
    private var diskProcess: Process?
    private var generation = UUID()
    private var previous: ServerLoadSample?
    private var disks: (files: [MountedFileSystem], sampledAt: ContinuousClock.Instant)?
    private let onLoad: (ServerLoad) -> Void
    private let onUnsupported: () -> Void

    init(onLoad: @escaping (ServerLoad) -> Void, onUnsupported: @escaping () -> Void) {
        self.onLoad = onLoad
        self.onUnsupported = onUnsupported
    }

    /// - Parameter arguments: ssh's, joining the tab's connection master.
    func start(arguments: [String], diskArguments: [String]) {
        stop()
        process = launch(arguments: arguments) { $0.receive($1) }
        if process != nil {
            diskProcess = launch(arguments: diskArguments) { $0.receiveDisks($1) }
        }
    }

    private func launch(arguments: [String],
                        receive: @escaping @MainActor @Sendable (ServerLoadWatch, String) -> Void) -> Process? {
        let generation = self.generation
        let process = Process()
        process.executableURL = URL(fileURLWithPath: SSHLaunch.executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let blocks = BlockSplitter()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for block in blocks.append(data) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.generation == generation else { return }
                        receive(self, block)
                    }
                }
            }
        }
        do {
            try process.run()
            return process
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return nil
        }
    }

    func stop() {
        generation = UUID()
        for child in [process, diskProcess].compactMap({ $0 }) {
            (child.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if child.isRunning { child.terminate() }
        }
        process = nil
        diskProcess = nil
        previous = nil
        disks = nil
    }

    private func receive(_ block: String) {
        guard process != nil else { return }
        if block.hasSuffix("\n\(ServerLoadScript.unsupported)\n") || block == "\(ServerLoadScript.unsupported)\n" {
            stop()
            onUnsupported()
            return
        }
        guard let sample = ServerLoadSample.parse(block) else { return }
        var load = sample.load(since: previous)
        if let disks, disks.sampledAt.duration(to: .now) < .seconds(ServerLoadScript.diskInterval * 3) {
            load.fileSystems = disks.files
        }
        previous = sample
        onLoad(load)
    }

    private func receiveDisks(_ block: String) {
        disks = (MountedFileSystem.parseList(block), .now)
    }

    /// Collects output and hands back each complete block. The reads come on
    /// a background queue and may cut a block anywhere.
    private final class BlockSplitter: @unchecked Sendable {
        private var buffer = ""
        private let lock = NSLock()

        func append(_ data: Data) -> [String] {
            lock.withLock {
                buffer += String(decoding: data, as: UTF8.self)
                var blocks: [String] = []
                while let end = buffer.range(of: "(?m)^(?:\(ServerLoadScript.blockEnd)|\(ServerLoadScript.unsupported))\n",
                                             options: .regularExpression) {
                    blocks.append(String(buffer[..<end.upperBound]))
                    buffer.removeSubrange(..<end.upperBound)
                }
                return blocks
            }
        }
    }
}
