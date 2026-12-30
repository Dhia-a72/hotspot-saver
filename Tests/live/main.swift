import AppKit
// Runs the real close/reopen steps with Calculator, using pretend network changes.
AppTraffic.becomeToolIfAsked()
var failures = 0
func expect(_ ok: Bool, _ what: String) { print(ok ? "ok      " : "FAILED  ", what); if !ok { failures += 1 } }
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
let calculator = SavedApp.at("/System/Applications/Calculator.app")!
guard calculator.running.isEmpty else { print("Close Calculator first, then run this again."); exit(2) }
let suite = "local.hotspotsaver.test"
UserDefaults().removePersistentDomain(forName: suite)
let model = AppModel(defaults: UserDefaults(suiteName: suite)!)
model.apps = [calculator]
var cards: [Card?] = []
model.showCard = { cards.append($0) }
func launch() { let o = NSWorkspace.OpenConfiguration(); o.activates = false; NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: calculator.path), configuration: o) }
let hotspot = NetworkState(kind: .hotspot, interface: "en0", gateways: ["172.20.10.1"]), home = NetworkState(kind: .normal, interface: "en0", gateways: ["192.168.1.1"])

launch(); wait(2.5); expect(!calculator.running.isEmpty, "Calculator opened")
model.networkChanged(hotspot); expect(model.active, "hotspot is counted")
wait(3.5); expect(cards.count == 1 && cards[0] == .closeApps([calculator]), "asks before closing"); expect(!calculator.running.isEmpty, "nothing closes without an answer")
model.networkChanged(NetworkState()); expect(!model.active, "offline stops counting"); model.networkChanged(hotspot); wait(3.5); expect(cards.count == 1, "a short disconnect doesn't ask again")
model.closeApps(); wait(8.5); expect(calculator.running.isEmpty, "Calculator closed"); expect(model.closed == [calculator], "remembered for later")
expect(AppModel(defaults: UserDefaults(suiteName: suite)!).closed == [calculator], "still remembered after a restart")
model.networkChanged(home); wait(3.5); expect(cards.last == .some(.reopen([calculator])), "offers to reopen on normal Wi-Fi"); expect(!model.active, "normal Wi-Fi isn't counted")
model.reopenApps(); wait(3); expect(!calculator.running.isEmpty && model.closed.isEmpty, "Calculator reopened")
model.setManual(true); expect(model.active, "manual switch counts this network")
model.networkChanged(NetworkState(kind: .normal, interface: "en0", gateways: ["10.0.0.1"])); expect(!model.active, "manual switch ends on another network")
func memoryCards() -> Int { cards.compactMap { $0 }.filter(\.isMemory).count }
model.pressureChanged(.yellow); wait(1); expect(memoryCards() == 0, "yellow doesn't interrupt you")
model.pressureChanged(.red); wait(1.5)
if case .some(.memory(let big)) = cards.compactMap({ $0 }).last { expect(memoryCards() == 1 && !big.isEmpty && big.allSatisfy(\.canQuit), "red shows a card with your biggest apps: \(big.map { "\($0.name) \(formatMemory($0.bytes))" }.joined(separator: ", "))") } else { expect(false, "red shows a card") }
model.pressureChanged(.green); model.pressureChanged(.red); wait(1.5); expect(memoryCards() == 1, "doesn't repeat right away")
model.shutDown(); wait(0.5)
var used = rusage(); getrusage(RUSAGE_CHILDREN, &used)
let seconds = Double(used.ru_utime.tv_sec + used.ru_stime.tv_sec) + Double(used.ru_utime.tv_usec + used.ru_stime.tv_usec) / 1_000_000
expect(seconds > 0 && seconds < 1, String(format: "counting tool uses little energy (%.2f s of processor time)", seconds))
calculator.running.forEach { $0.terminate() }; wait(1)
UserDefaults().removePersistentDomain(forName: suite)
print(failures == 0 ? "All live checks passed" : "\(failures) live checks failed"); exit(failures == 0 ? 0 : 1)
