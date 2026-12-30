import Foundation

// Pure logic, with no system calls, so Tests/ can check all of it.

/// Reads `nettop -P -x -d -L 0 -J bytes_in,bytes_out`. The first block holds
/// totals from before we started, so it is skipped; later blocks are deltas.
struct NettopParser {
    struct Row: Equatable { let name: String; let pid: Int32; let bytes: UInt64 }
    private var blocks = 0

    mutating func parse(_ line: String) -> Row? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix(",bytes_in") { blocks += 1; return nil }
        guard blocks > 1 else { return nil }
        var parts = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        guard parts.count >= 3, let sent = UInt64(parts[parts.count - 1]), let received = UInt64(parts[parts.count - 2]) else { return nil }
        let process = parts[0..<(parts.count - 2)].joined(separator: ",")
        guard let dot = process.lastIndex(of: "."), let pid = Int32(process[process.index(after: dot)...]) else { return nil }
        let bytes = received &+ sent
        return bytes > 0 ? Row(name: String(process[..<dot]), pid: pid, bytes: bytes) : nil
    }
}

/// Turns an ever-growing counter into deltas. A counter that goes down
/// (restart, network card reset) becomes the new starting point.
struct CounterDelta {
    private var last: UInt64?
    mutating func update(_ value: UInt64) -> UInt64 {
        defer { last = value }
        guard let last, value >= last else { return 0 }
        return value - last
    }
    mutating func reset() { last = nil }
}

/// Data used on hotspots: this session, per app, and per day.
struct Ledger: Codable, Equatable {
    static let sessionGap: TimeInterval = 30 * 60
    var sessionBytes: UInt64 = 0
    var sessionApps: [String: UInt64] = [:]
    var lastSeen: Date?
    var days: [String: UInt64] = [:]

    /// Returns true for a new session, false when a short break is continued.
    mutating func connect(at now: Date) -> Bool {
        if let lastSeen, now >= lastSeen, now.timeIntervalSince(lastSeen) < Self.sessionGap { self.lastSeen = now; return false }
        startOver(at: now)
        return true
    }
    mutating func startOver(at now: Date) { sessionBytes = 0; sessionApps = [:]; lastSeen = now }
    mutating func add(total: UInt64, at now: Date, calendar: Calendar = .current) {
        lastSeen = now
        sessionBytes += total
        guard total > 0 else { return }
        days[Self.key(now, calendar), default: 0] += total
        if days.count > 62 { for old in days.keys.sorted().dropLast(62) { days[old] = nil } }
    }
    mutating func add(app: String, bytes: UInt64) { sessionApps[app, default: 0] += bytes }

    func today(_ now: Date, calendar: Calendar = .current) -> UInt64 { days[Self.key(now, calendar)] ?? 0 }
    func month(_ now: Date, calendar: Calendar = .current) -> UInt64 {
        let prefix = Self.key(now, calendar).prefix(7)
        return days.filter { $0.key.hasPrefix(prefix) }.values.reduce(0, +)
    }
    func top(_ count: Int) -> [(name: String, bytes: UInt64)] {
        sessionApps.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(count).map { (name: $0.key, bytes: $0.value) }
    }
    static func key(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// Alerts once at the limit, then once for each further multiple of it.
struct LimitWatcher {
    private var alerted: UInt64 = 0
    mutating func shouldAlert(used: UInt64, limit: UInt64) -> Bool {
        guard limit > 0 else { return false }
        let step = used / limit
        defer { alerted = step }
        return step > alerted
    }
    /// Counts what was already used as seen, so a restart doesn't repeat an alert.
    mutating func prime(used: UInt64, limit: UInt64) { alerted = limit > 0 ? used / limit : 0 }
}

enum HotspotRule {
    /// macOS marks iPhone hotspots as "expensive"; 172.20.10.1 is the iPhone's fixed address.
    static func isHotspot(expensive: Bool, gateways: [String]) -> Bool {
        expensive || gateways.contains { $0.hasPrefix("172.20.10.") }
    }
}

enum AppPath {
    /// "/Applications/Brave Browser.app/Contents/…/Helper.app/…" gives "/Applications/Brave Browser.app".
    static func outermostApp(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : nil }
        return String(path[..<range.lowerBound]) + ".app"
    }
    static func isSystem(_ path: String) -> Bool {
        ["/System/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/"].contains { path.hasPrefix($0) } && !path.hasPrefix("/usr/local/")
    }
}

/// macOS's own memory pressure level: the green, yellow and red in Activity Monitor.
enum Pressure: Int {
    case green = 1, yellow = 2, red = 4
    init(level: Int32) { self = level >= 4 ? .red : level >= 2 ? .yellow : .green }
}

/// Alerts as soon as memory turns red, but not again and again while it goes back and forth.
struct RedAlert {
    static let pause: TimeInterval = 10 * 60
    private var wasRed = false
    private var last: Date?
    mutating func shouldAlert(_ pressure: Pressure, at now: Date) -> Bool {
        defer { wasRed = pressure == .red }
        guard pressure == .red, !wasRed else { return false }
        if let last, now >= last, now.timeIntervalSince(last) < Self.pause { return false }
        last = now
        return true
    }
}

/// Memory in the units Activity Monitor uses (1 GB = 1024 MB).
func formatMemory(_ bytes: UInt64) -> String {
    let mb = Double(bytes) / 1_048_576
    return mb >= 1000 ? String(format: "%.2f GB", mb / 1024) : String(format: "%.0f MB", mb)
}

func formatBytes(_ bytes: UInt64) -> String {
    let mb = Double(bytes) / 1_000_000
    if mb >= 1000 { return String(format: "%.2f GB", mb / 1000) }
    if mb >= 10 { return String(format: "%.0f MB", mb) }
    if mb >= 0.1 { return String(format: "%.1f MB", mb) }
    return bytes == 0 ? "0 MB" : "< 0.1 MB"
}
