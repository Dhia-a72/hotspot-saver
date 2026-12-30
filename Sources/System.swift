import AppKit
import Darwin
import Network

struct NetworkState: Equatable {
    enum Kind { case offline, normal, hotspot }
    var kind: Kind = .offline
    var interface: String?
    var isWiFi = true
    var lowData = false
    var gateways: [String] = []
}

final class NetworkWatcher {
    private let monitor = NWPathMonitor()
    func start(_ changed: @escaping (NetworkState) -> Void) {
        monitor.pathUpdateHandler = { path in
            var state = NetworkState()
            // Skip VPN tunnels (utun), so data is counted once, on the real connection.
            let real = path.availableInterfaces.first { $0.type != .other && $0.type != .loopback }
            state.interface = real?.name
            state.isWiFi = real?.type == .wifi
            state.lowData = path.isConstrained
            state.gateways = path.gateways.map { gateway in
                if case .hostPort(let host, _) = gateway { return "\(host)" }
                return "\(gateway)"
            }
            if path.status == .satisfied {
                state.kind = HotspotRule.isHotspot(expensive: path.isExpensive, gateways: state.gateways) ? .hotspot : .normal
            }
            DispatchQueue.main.async { changed(state) }
        }
        monitor.start(queue: DispatchQueue(label: "network", qos: .utility))
    }
}

enum InterfaceCounter {
    /// Bytes in + out since the Mac started, from the 64-bit kernel counters.
    static func total(_ interface: String) -> UInt64? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        length += 4096
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 8)
        defer { buffer.deallocate() }
        guard sysctl(&mib, 6, buffer, &length, nil, 0) == 0 else { return nil }
        let index = if_nametoindex(interface)
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= length {
            let header = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
            guard header.ifm_msglen > 0 else { break }
            if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                let info = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                if UInt32(info.ifm_index) == index { return info.ifm_data.ifi_ibytes &+ info.ifm_data.ifi_obytes }
            }
            offset += Int(header.ifm_msglen)
        }
        return nil
    }
}

/// Runs Apple's `nettop` for per-app numbers, only while on a hotspot.
final class AppTraffic {
    private var pid: pid_t = 0
    private var terminal: FileHandle?
    private var wanted = false
    private var generation = 0
    private let queue = DispatchQueue(label: "nettop", qos: .utility)
    var onRow: ((String, UInt64) -> Void)?

    func start(wifi: Bool) {
        stop()
        wanted = true
        launch(wifi: wifi)
    }

    private func launch(wifi: Bool) {
        // nettop holds its output back when writing to a pipe, so give it a terminal.
        var master: Int32 = 0, slave: Int32 = 0
        var device = [CChar](repeating: 0, count: 128)
        guard openpty(&master, &slave, &device, nil, nil) == 0 else { return }
        generation += 1
        let mine = generation
        let child = Self.spawn(["-P", "-x", "-d", "-L", "0", "-s", "5", "-t", wifi ? "wifi" : "external", "-J", "bytes_in,bytes_out"], terminal: device)
        close(slave)
        guard child > 0 else { close(master); return }
        let reader = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        var parser = NettopParser()
        var pending = Data()
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.queue.async {
                pending.append(data)
                while let newline = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending = Data(pending[pending.index(after: newline)...])
                    if let row = parser.parse(line) {
                        let app = AppIdentity.shared.name(pid: row.pid, fallback: row.name)
                        DispatchQueue.main.async { if let self, self.generation == mine { self.onRow?(app, row.bytes) } }
                    }
                }
            }
        }
        let exit = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self] in
            exit.cancel()
            var status: Int32 = 0
            waitpid(child, &status, 0)
            guard let self, self.wanted, self.generation == mine else { return }
            self.pid = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if self.wanted, self.generation == mine { self.launch(wifi: wifi) } }
        }
        exit.resume()
        pid = child
        terminal = reader
    }

    private static let flag = "--run-nettop"

    /// Call first in main. `spawn` starts this same program again with a flag; that copy makes
    /// the terminal its controlling one and then becomes nettop. If the app ends for any reason,
    /// even a crash, macOS hangs up the terminal and nettop ends too. Without this, nettop
    /// stays behind and spins at full speed.
    static func becomeToolIfAsked() {
        guard CommandLine.arguments.count > 1, CommandLine.arguments[1] == flag else { return }
        let takeTerminal: UInt = 0x2000_7461 // TIOCSCTTY, a macro Swift can't import
        guard ioctl(0, takeTerminal, 0) == 0 else { exit(1) }
        var arguments: [UnsafeMutablePointer<CChar>?] = (["nettop"] + CommandLine.arguments.dropFirst(2)).map { strdup($0) } + [nil]
        execv("/usr/bin/nettop", &arguments)
        exit(1)
    }

    private static func spawn(_ options: [String], terminal: [CChar]) -> pid_t {
        guard let program = Bundle.main.executablePath else { return 0 }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        // Input is the terminal too, not /dev/null: an ended input also makes nettop spin.
        posix_spawn_file_actions_addopen(&actions, 0, terminal, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var arguments: [UnsafeMutablePointer<CChar>?] = ([program, flag] + options).map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, program, &actions, &attributes, &arguments, environ) == 0 ? pid : 0
    }

    func stop() {
        wanted = false
        generation += 1
        terminal?.readabilityHandler = nil
        if pid > 0 { kill(pid, SIGTERM) }
        pid = 0
        terminal = nil
    }
}

/// Finds which app a process belongs to, so helpers count toward their app.
final class AppIdentity {
    static let shared = AppIdentity()
    static let system = "macOS system"
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsible.self) }
    private let lock = NSLock()
    private var names: [String: String] = [:]

    func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, 4096) > 0 ? String(cString: buffer) : nil
    }

    /// The app's folder ("/Applications/X.app"), or nil when it isn't an app.
    func appPath(_ pid: pid_t) -> String? {
        if let owner = responsible?(pid), owner > 0, let path = path(owner), let app = AppPath.outermostApp(path) { return app }
        return path(pid).flatMap(AppPath.outermostApp)
    }

    func name(pid: pid_t, fallback: String) -> String {
        if let app = appPath(pid) { return name(app: app) }
        guard let path = path(pid) else { return fallback }
        return AppPath.isSystem(path) ? Self.system : (path as NSString).lastPathComponent
    }

    func name(app: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let known = names[app] { return known }
        let name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        names[app] = name
        return name
    }
}

struct MemoryApp: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let name: String
    let bytes: UInt64
    let canQuit: Bool
}

struct MemorySummary: Equatable {
    var used: UInt64 = 0
    var total: UInt64 = ProcessInfo.processInfo.physicalMemory
    var swap: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var pressure: Pressure = .green
}

enum MemoryReader {
    static func summary() -> MemorySummary {
        var result = MemorySummary()
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if status == KERN_SUCCESS {
            // Like Activity Monitor: everything that isn't free or a cache macOS can drop.
            let page = UInt64(getpagesize())
            let free = UInt64(stats.free_count) - min(UInt64(stats.speculative_count), UInt64(stats.free_count))
            result.cached = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page
            result.compressed = UInt64(stats.compressor_page_count) * page
            result.used = result.total - min(result.total, result.cached + free * page)
        }
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { result.swap = swap.xsu_used }
        result.pressure = pressure().color
        return result
    }

    /// The color, and how high the graph is (0 to 1). Two tiny reads, cheap enough to repeat all day.
    static func pressure() -> (color: Pressure, height: Double) {
        func read(_ name: String, _ fallback: Int32) -> Int32 {
            var value = fallback, size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : fallback
        }
        let free = Double(read("kern.memorystatus_level", 100)) / 100
        return (Pressure(level: read("kern.memorystatus_vm_pressure_level", 1)), min(max(1 - free, 0), 1))
    }

    /// Memory per app, helpers included. Same measure as Activity Monitor's Memory column.
    static func apps(quittable: Set<String>) -> [MemoryApp] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard found > 0 else { return [] }
        var totals: [String: UInt64] = [:]
        for pid in pids.prefix(Int(found)) where pid > 0 {
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard status == 0, let app = AppIdentity.shared.appPath(pid) else { continue }
            totals[app, default: 0] += info.ri_phys_footprint
        }
        return totals.map { MemoryApp(path: $0.key, name: AppIdentity.shared.name(app: $0.key), bytes: $0.value, canQuit: quittable.contains($0.key)) }
            .sorted { $0.bytes > $1.bytes }
    }
}
