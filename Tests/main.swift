import Foundation

var failures = 0, checks = 0
func expect(_ ok: Bool, _ what: String, line: Int = #line) { checks += 1; if !ok { failures += 1; print("FAILED line \(line): \(what)") } }

// Parser: skips the first block, handles dots, spaces and commas in names.
var p = NettopParser()
expect(p.parse(",bytes_in,bytes_out,") == nil, "header")
expect(p.parse("Old.1,900,900,") == nil, "first block is ignored")
_ = p.parse(",bytes_in,bytes_out,\r")
expect(p.parse("Brave Browser H.2817,100,25,\r") == .init(name: "Brave Browser H", pid: 2817, bytes: 125), "name with spaces")
expect(p.parse("com.apple.x.y.42,1,0,") == .init(name: "com.apple.x.y", pid: 42, bytes: 1), "name with dots")
expect(p.parse("a,b.7,1,2,") == .init(name: "a,b", pid: 7, bytes: 3), "name with comma")
expect(p.parse("idle.9,0,0,") == nil, "idle rows")
for bad in ["", "garbage", "x.1,abc,2,", "nopid,1,2,", ",,,", "x.1,-5,2,"] { expect(p.parse(bad) == nil, "bad line: \(bad)") }

// Counter: starts at zero, survives a reset.
var c = CounterDelta()
expect(c.update(1000) == 0, "first reading is the baseline"); expect(c.update(1500) == 500, "delta")
expect(c.update(200) == 0, "counter went down"); expect(c.update(260) == 60, "continues after a reset")
c.reset(); expect(c.update(9000) == 0, "reset")

// Ledger
var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Africa/Algiers")!
func day(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))! }
var l = Ledger()
expect(l.connect(at: day(12, 25, 10)), "first connection is a new session")
l.add(total: 300, at: day(12, 25, 10, 5), calendar: cal); l.add(app: "Brave", bytes: 200); l.add(app: "Beeper", bytes: 90); l.add(app: "Brave", bytes: 10)
expect(!l.connect(at: day(12, 25, 10, 20)), "short break continues"); expect(l.sessionBytes == 300, "kept after short break")
expect(l.top(1).first?.name == "Brave" && l.top(1).first?.bytes == 210, "top app"); expect(l.top(5).count == 2, "top list size")
expect(l.connect(at: day(12, 25, 12)), "long break is a new session")
expect(l.sessionBytes == 0 && l.sessionApps.isEmpty, "new session starts at zero"); expect(l.today(day(12, 25, 13), calendar: cal) == 300, "today is kept")
l.add(total: 50, at: day(12, 25, 23, 59), calendar: cal); l.add(total: 70, at: day(12, 26, 0, 1), calendar: cal)
expect(l.today(day(12, 26, 1), calendar: cal) == 70, "midnight starts a new day"); expect(l.sessionBytes == 120, "session crosses midnight")
expect(l.month(day(12, 31, 1), calendar: cal) == 420, "month total"); expect(l.month(day(1, 1, 1), calendar: cal) == 0, "other month")
expect(l.connect(at: day(12, 1, 1)), "clock moved back starts a new session")
for i in 0..<100 { l.add(total: 1, at: day(1, 1, 12).addingTimeInterval(Double(i) * 86400), calendar: cal) }
expect(l.days.count == 62, "old days are removed")
let copy = try! JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(l)); expect(copy == l, "saves and loads")

// Limit
var w = LimitWatcher()
expect(!w.shouldAlert(used: 499, limit: 500), "below"); expect(w.shouldAlert(used: 500, limit: 500), "at limit")
expect(!w.shouldAlert(used: 900, limit: 500), "only once"); expect(w.shouldAlert(used: 1700, limit: 500), "one alert for a jump")
expect(!w.shouldAlert(used: 1800, limit: 500), "not repeated"); expect(!w.shouldAlert(used: 9999, limit: 0), "no limit")
w.prime(used: 700, limit: 500); expect(!w.shouldAlert(used: 800, limit: 500), "restart doesn't repeat"); expect(w.shouldAlert(used: 1000, limit: 500), "next multiple")

// Hotspot rule, paths, text
expect(HotspotRule.isHotspot(expensive: true, gateways: []), "expensive"); expect(HotspotRule.isHotspot(expensive: false, gateways: ["172.20.10.1"]), "iPhone address")
expect(!HotspotRule.isHotspot(expensive: false, gateways: ["192.168.1.1", "172.20.1.1"]), "home Wi-Fi")
expect(AppPath.outermostApp("/Applications/Brave Browser.app/Contents/Frameworks/A.framework/Helpers/Helper.app/Contents/MacOS/Helper") == "/Applications/Brave Browser.app", "outer app")
expect(AppPath.outermostApp("/usr/sbin/mDNSResponder") == nil, "not an app"); expect(AppPath.outermostApp("/opt/my.application/bin/x") == nil, "similar name")
expect(AppPath.isSystem("/usr/libexec/apsd") && !AppPath.isSystem("/usr/local/bin/node"), "system paths")
expect(formatBytes(0) == "0 MB" && formatBytes(40_000) == "< 0.1 MB" && formatBytes(2_340_000) == "2.3 MB" && formatBytes(340_000_000) == "340 MB" && formatBytes(1_500_000_000) == "1.50 GB", "text")

// Memory pressure
expect([0, 1, 2, 3, 4, 9].map { Pressure(level: $0) } == [.green, .green, .yellow, .yellow, .red, .red], "pressure colors")
var r = RedAlert(); let t = day(12, 25, 15)
expect(!r.shouldAlert(.green, at: t) && !r.shouldAlert(.yellow, at: t), "no alert before red"); expect(r.shouldAlert(.red, at: t), "alerts at once on red")
expect(!r.shouldAlert(.red, at: t.addingTimeInterval(3600)), "not repeated while it stays red"); _ = r.shouldAlert(.green, at: t)
r = RedAlert(); _ = r.shouldAlert(.red, at: t); _ = r.shouldAlert(.yellow, at: t.addingTimeInterval(60))
expect(!r.shouldAlert(.red, at: t.addingTimeInterval(120)), "no second alert within 10 minutes"); _ = r.shouldAlert(.green, at: t.addingTimeInterval(700))
expect(r.shouldAlert(.red, at: t.addingTimeInterval(800)), "alerts again later")
expect(formatMemory(1_675_037_245) == "1.56 GB" && formatMemory(104_857_600) == "100 MB" && formatMemory(0) == "0 MB", "memory text")

print(failures == 0 ? "All \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
