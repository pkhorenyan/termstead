import Foundation
import Testing
@testable import Termstead

@MainActor
struct ServerLoadTests {
    @Test func hoverFollowsThePointerAndAllowsEnteringThePopover() {
        var state = LoadPopoverState()
        state.hover(.system, entering: true)
        #expect(state.pending == .show(.system))
        state.hover(.disk, entering: true)
        state.hover(.system, entering: false)
        state.apply(.show(.system))
        #expect(state.active == nil)
        state.apply(.show(.disk))
        #expect(state.active == .disk)
        state.hover(.disk, entering: false)
        #expect(state.pending == .hide)
        state.insideDetails = true
        state.apply(.hide)
        #expect(state.active == .disk)
        state.insideDetails = false
        state.apply(.hide)
        #expect(state.active == nil)
    }

    @Test func clicksStillWorkAndCancelPendingHover() {
        var state = LoadPopoverState()
        state.hover(.disk, entering: true)
        state.click(.network)
        state.apply(.show(.disk))
        state.hover(.system, entering: true)
        #expect(state.pending == nil)
        #expect(state.active == .network)
        state.click(.network)
        #expect(state.active == nil)
    }

    @Test func aFullMinuteStartsAtTheChartEdge() {
        let end = Date(timeIntervalSinceReferenceDate: 100)
        let start = end.addingTimeInterval(-ServerLoad.historyDuration)
        let preview = ServerLoadPreview.history(endingAt: end)
        #expect(preview.first?.time == start)

        var readings = [
            ServerLoad.Reading(time: start.addingTimeInterval(-5), cpu: 0.1, memory: 0, receive: nil, send: nil),
            .init(time: start.addingTimeInterval(-1), cpu: 0.2, memory: 0, receive: nil, send: nil),
            .init(time: start.addingTimeInterval(1), cpu: 0.6, memory: 0, receive: nil, send: nil)
        ]
        ServerLoad.trimHistory(&readings, endingAt: end)
        #expect(readings.first?.time == start.addingTimeInterval(-1))
        let points = ServerLoad.chartSamples(readings.map { ($0.time, $0.cpu) }, endingAt: end)
        #expect(points.first?.time == start)
        #expect(abs((points.first?.value ?? -1) - 0.4) < 0.0001)
    }

    @Test func theLeftEdgeStaysEmptyUntilThereIsHistory() {
        let end = Date(timeIntervalSinceReferenceDate: 100)
        let start = end.addingTimeInterval(-ServerLoad.historyDuration)
        let first = start.addingTimeInterval(2)
        let recent: [ServerLoad.ChartSample] = [(first, 0.5), (end, 0.6)]
        #expect(ServerLoad.chartSamples(recent, endingAt: end).first?.time == first)
        let longGap: [ServerLoad.ChartSample] = [(start.addingTimeInterval(-10), 0.2)] + recent
        #expect(ServerLoad.chartSamples(longGap, endingAt: end).first?.time == first)
        let missing: [ServerLoad.ChartSample] = [(start.addingTimeInterval(-1), nil)] + recent
        #expect(ServerLoad.chartSamples(missing, endingAt: end).first?.time == first)
    }

    @Test func parsesMultipleInterfacesWithTheDefaultFirst() throws {
        let details = try #require(ServerNetworkDetails.parse("""
        @interfaces
        primary\teth5
        link\teth2\t1\t2500\t02:00:00:00:00:01
        link\teth5\t1\t10000\t02:00:00:00:00:05
        link\twg0\t0\t-1\t00:00:00:00:00:00
        address\teth2\t198.51.100.10
        address\teth5\t192.0.2.10
        address\teth5\t2001:db8::10
        address\teth5\t192.0.2.10
        address\tlo\t127.0.0.1
        """))
        #expect(details.interfaces == [
            .init(name: "eth5", addresses: ["192.0.2.10"], speedMbps: 10_000, isDefault: true, macAddress: "02:00:00:00:00:05"),
            .init(name: "eth2", addresses: ["198.51.100.10"], speedMbps: 2_500, isDefault: true, macAddress: "02:00:00:00:00:01"),
            .init(name: "wg0", addresses: [], speedMbps: nil, isDefault: false)
        ])
        #expect(details.interfaces.first?.linkSpeed == "10 Gb/s")
        #expect(details.primaryInterface?.name == "eth5")
        #expect(ServerNetworkDetails.parse("@interfaces")?.interfaces.isEmpty == true)
        #expect(ServerNetworkDetails.parse("") == nil)
    }

    /// One block as `ServerLoadScript` prints it on a Debian server.
    private func block(cpu: String = "cpu  4705 356 584 3699 23 23 0 0 0 0",
                       received: UInt64 = 98_765, sent: UInt64 = 4_321, uptime: Double = 12_345.67,
                       memAvailable: Bool = true) -> String {
        """
        @stat
        \(cpu)
        @mem
        MemTotal: 4026532 kB
        MemFree: 1048576 kB
        \(memAvailable ? "MemAvailable: 2013266 kB" : "")
        Buffers: 102400 kB
        Cached: 512000 kB
        @net
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo:  555555     100    0    0    0     0          0         0   555555     100    0    0    0     0       0          0
          eth0: \(received)     812    0    0    0     0          0         0 \(sent)     640    0    0    0     0       0          0
        @fs
        40581564 22316164 22299780 1024 /
        20971521 0 -1 1024 /var/storage pool
        10485760 8388608 8388608 1024 /data
        @up
        \(uptime) 23456.78
        0.52 0.40 0.31 1/123 4567
        @end
        """
    }

    @Test func oneBlockGivesMemoryDiskAndLoad() throws {
        let sample = try #require(ServerLoadSample.parse(block()))
        #expect(sample.memoryTotal == 4_026_532 * 1024)
        #expect(sample.memoryAvailable == 2_013_266 * 1024)
        #expect(sample.received == 98_765 && sample.sent == 4_321, "loopback is left out")
        let fileSystems: [MountedFileSystem] = [
            .init(path: "/", used: 18_265_400 * 1024, available: 22_299_780 * 1024, percent: 46),
            .init(path: "/data", used: 2_097_152 * 1024, available: 8_388_608 * 1024, percent: 20),
            .init(path: "/var/storage pool", used: 20_971_521 * 1024, available: 0, percent: 100)
        ]
        #expect(sample.fileSystems == fileSystems)
        #expect(sample.fileSystems.first { $0.path == "/" }?.isNearlyFull == false)
        #expect(sample.fileSystems.filter(\.isNearlyFull).map(\.path) == ["/var/storage pool"])
        #expect(sample.loadAverage == [0.52, 0.40, 0.31])
        #expect(sample.uptime == 12_345.67)

        let load = sample.load(since: nil)
        #expect(load.cpu == nil, "a share needs two samples")
        #expect(load.fileSystems == sample.fileSystems)
        #expect(load.receiveRate == nil)
        #expect(load.memoryUsed == (4_026_532 - 2_013_266) * 1024)
    }

    @Test func twoBlocksGiveTheCPUShareAndTheRates() throws {
        let first = try #require(ServerLoadSample.parse(block()))
        // 100 more jiffies, 25 of them idle or waiting: 75% busy.
        let second = try #require(ServerLoadSample.parse(block(cpu: "cpu  4775 356 589 3719 28 23 0 0 0 0",
                                                               received: 98_765 + 3_000_000, sent: 4_321 + 6_000,
                                                               uptime: 12_348.67)))
        let load = second.load(since: first)
        #expect(load.cpu == 0.75)
        #expect(load.ioWait == 0.05)
        #expect(load.receiveRate == 1_000_000)
        #expect(load.sendRate == 2_000)
    }

    @Test func swapAndInodesComeFromTheSameReadingsAsMemoryAndDiskSpace() throws {
        let text = block().replacingOccurrences(of: "@net", with: """
        SwapTotal: 1048576 kB
        SwapFree: 786432 kB
        @net
        """).replacingOccurrences(of: "10485760 8388608 8388608 1024 /data",
                                  with: "v2 10485760 8388608 8388608 1024 15000 0 /data pool")
        let load = try #require(ServerLoadSample.parse(text)).load(since: nil)
        #expect(load.ioWait == nil)
        #expect(load.memoryAvailable == 2_013_266 * 1024)
        #expect(load.swap == .init(used: 256 * 1_048_576, total: 1_048_576 * 1024))
        #expect(load.fileSystems.first { $0.path == "/data pool" }?.freeInodes == 0)
        #expect(load.fileSystems.first { $0.path == "/" }?.freeInodes == nil)
        #expect(MountedFileSystem.parse("v2 100 80 75 4096 0 0 /")?.freeInodes == nil)
    }

    @Test func diskSamplerSkipsSnapImagesAndWarnsOnlyForWritableMounts() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["snap", "archive pool", "data"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name),
                                                    withIntermediateDirectories: true)
        }
        let mounts = """
        /dev/root / ext4 ro,relatime 0 0
        /dev/loop0 \(folder.path)/snap squashfs ro,nodev 0 0
        /dev/sdb1 \(folder.path)/archive\\040pool ext4 nodev,ro 0 0
        /dev/sdc1 \(folder.path)/data ext4 rw,relatime 0 0

        """
        try Data(mounts.utf8).write(to: folder.appendingPathComponent("mounts"))
        // Run one iteration of the actual shell loop with a full disk at each path.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.currentDirectoryURL = folder
        let fixture = """
        stat() {
          shift 3
          for mount in "$@"; do echo "v2 100 0 0 4096 100 0 $mount"; done
        }
        sleep() { return 1; }

        """
        process.arguments = ["-c", fixture + ServerLoadScript.diskText.replacingOccurrences(of: "/proc/mounts", with: "./mounts")]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let files = MountedFileSystem.parseList(output)
        #expect(files.map(\.path) == ["/", folder.path + "/archive pool", folder.path + "/data"])
        #expect(files.filter(\.isNearlyFull).map(\.path) == [folder.path + "/data"])
        #expect(files.filter(\.isReadOnly).map(\.path) == ["/", folder.path + "/archive pool"])
    }

    @Test func aRecedingIOWaitCounterDoesNotGiveAFalseReading() throws {
        let first = try #require(ServerLoadSample.parse(block()))
        let second = try #require(ServerLoadSample.parse(block(cpu: "cpu  4775 356 589 3719 20 23 0 0 0 0")))
        #expect(second.load(since: first).ioWait == nil)
    }

    @Test func countersThatGoBackGiveNoRate() throws {
        let first = try #require(ServerLoadSample.parse(block(received: 5_000_000)))
        let second = try #require(ServerLoadSample.parse(block(received: 1_000, uptime: 12_348.67)))
        #expect(second.load(since: first).receiveRate == nil)
    }

    /// Before Linux 3.14 there is no MemAvailable.
    @Test func olderKernelsCountFreePlusCaches() throws {
        let sample = try #require(ServerLoadSample.parse(block(memAvailable: false)))
        #expect(sample.memoryAvailable == (1_048_576 + 102_400 + 512_000) * 1024)
    }

    @Test func aBlockWithoutCPUOrMemoryIsNothing() {
        #expect(ServerLoadSample.parse("@stat\n@mem\n@end") == nil)
        #expect(ServerLoadSample.parse("garbage") == nil)
    }

    @Test func theFiguresReadShort() {
        #expect(ServerLoad.bytes(0) == "0 B")
        #expect(ServerLoad.percent(0.124) == "12%")
        #expect(ServerLoad.gigabytes(1_503_238_553) == "1.4")
        #expect(ServerLoad.gigabytes(34_359_738_368) == "32")
        #expect(ServerLoad.rate(nil) == "–")
        #expect(ServerLoad.rate(512) == "512 B/s")
        #expect(ServerLoad.rate(48_500) == "48 KB/s")
        #expect(ServerLoad.rate(1_250_000) == "1.2 MB/s" || ServerLoad.rate(1_250_000) == "1.3 MB/s")
        #expect(ServerLoad.duration(3 * 86_400 + 4 * 3_600 + 60) == "3 d 4 h")
        #expect(ServerLoad.duration(2 * 3_600 + 5 * 60) == "2 h 5 min")
    }

    @Test func aFreshWatchKeepsTheLastShareUntilItHasItsOwn() throws {
        let earlier = try #require(ServerLoadSample.parse(block())).load(since: nil)
        var shown = earlier
        shown.cpu = 0.4
        shown.receiveRate = 10
        let fresh = earlier.filling(from: shown)
        #expect(fresh.cpu == 0.4 && fresh.receiveRate == 10)
    }

    @Test func onlyTheTabInFrontIsWatched() {
        let store = ConnectionStore()
        for name in ["a", "b", "c"] {
            store.add(Connection(sessionID: nil, title: name, address: name, keyDescription: ""))
        }
        #expect(store.connections.allSatisfy { !$0.watchesLoad }, "off until Settings turns it on")
        store.watchesServerLoad = true
        #expect(store.connections.map(\.watchesLoad) == [false, false, true])
        store.activeID = store.connections[0].id
        #expect(store.connections.map(\.watchesLoad) == [true, false, false])
        store.close(store.connections[0].id)
        #expect(store.connections.map(\.watchesLoad) == [true, false])
        store.watchesServerLoad = false
        #expect(store.connections.allSatisfy { !$0.watchesLoad })
    }
}
