import AppKit
import ServiceManagement

struct SavedApp: Codable, Equatable, Identifiable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let path: String
    var enabled = true

    var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated } }

    static func at(_ path: String) -> SavedApp? {
        guard let id = Bundle(path: path)?.bundleIdentifier else { return nil }
        return SavedApp(bundleID: id, name: AppIdentity.shared.name(app: path), path: path)
    }
}

enum Card: Equatable {
    case closeApps([SavedApp])
    case limit(used: UInt64, top: String?)
    case reopen([SavedApp])
    case memory([MemoryApp])
    var isMemory: Bool { if case .memory = self { return true } else { return false } }
}

struct PressurePoint: Equatable { let color: Pressure; let height: Double }

final class AppModel: ObservableObject {
    enum Tab: String, CaseIterable { case data = "Data", memory = "RAM", settings = "Settings" }

    @Published private(set) var network = NetworkState()
    @Published private(set) var manual = false
    @Published private(set) var ledger = Ledger()
    @Published private(set) var closed: [SavedApp] = [] { didSet { save(closed, "closedApps") } }
    @Published private(set) var memory = MemorySummary()
    @Published private(set) var memoryApps: [MemoryApp] = []
    @Published private(set) var pressure = Pressure.green
    @Published private(set) var history: [PressurePoint] = []
    @Published private(set) var confirming: String?
    @Published private(set) var note: String?
    @Published private(set) var opensAtLogin = false
    @Published var apps: [SavedApp] = [] { didSet { save(apps, "appsToClose") } }
    @Published var limitMB = 500 { didSet { defaults.set(limitMB, forKey: "limitMB"); limit.prime(used: ledger.sessionBytes, limit: limitBytes) } }
    @Published var tab = Tab.data { didSet { updateMemoryTimer() } }

    var showCard: (Card?) -> Void = { _ in }
    var statusChanged: () -> Void = {}
    var openWindow: () -> Void = {}

    var active: Bool { network.kind == .hotspot || (manual && network.kind == .normal) }
    var limitBytes: UInt64 { UInt64(limitMB) * 1_000_000 }
    var appsToClose: [SavedApp] { apps.filter { $0.enabled && !$0.running.isEmpty } }

    private let defaults: UserDefaults
    private let watcher = NetworkWatcher()
    private let traffic = AppTraffic()
    private var counter = CounterDelta()
    private var limit = LimitWatcher()
    private var countingOn: String?
    private var manualGateways: [String] = []
    private var timer: Timer?
    private var ticks = 0
    private var popoverOpen = false
    private var memoryTimer: Timer?
    private var pressureTimer: Timer?
    private var pressureTicks = 0
    private var redAlert = RedAlert()
    private var noteID = 0
    private var stateID = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ledger = load("ledger") ?? Ledger()
        closed = load("closedApps") ?? []
        if let saved = defaults.object(forKey: "limitMB") as? Int, saved > 0 { limitMB = saved }
        apps = load("appsToClose") ?? ["Beeper Desktop", "Discord", "Spotify", "OneDrive"].compactMap { SavedApp.at("/Applications/\($0).app") }
    }

    func start() {
        opensAtLogin = SMAppService.mainApp.status == .enabled
        traffic.onRow = { [weak self] app, bytes in self?.ledger.add(app: app, bytes: bytes) }
        watcher.start { [weak self] in self?.networkChanged($0) }
        checkPressure()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.checkPressure() }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        pressureTimer = timer
    }

    func shutDown() {
        if countingOn != nil { tick() }
        traffic.stop()
        save(ledger, "ledger")
    }

    // MARK: Network

    func networkChanged(_ new: NetworkState) {
        guard new != network else { return }
        network = new
        // The manual switch belongs to one network, not to the next one you join.
        if manual, new.kind != .offline, new.gateways != manualGateways { manual = false }
        update()
    }

    func setManual(_ on: Bool) {
        manual = on
        manualGateways = network.gateways
        update()
    }

    private func update() {
        let interface = active ? network.interface : nil
        var isNew = false
        if interface != countingOn {
            stopCounting()
            if let interface { isNew = startCounting(interface) }
        }
        statusChanged()
        // Wait a moment before asking anything: networks flicker while connecting.
        stateID += 1
        let mine = stateID
        if isNew { pendingQuestion = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.stateID == mine else { return }
            if self.active, self.pendingQuestion {
                self.pendingQuestion = false
                let open = self.appsToClose
                if !open.isEmpty { self.showCard(.closeApps(open)) }
            } else if !self.active, self.network.kind == .normal {
                self.pendingQuestion = false
                self.showCard(self.closed.isEmpty ? nil : .reopen(self.closed))
            }
        }
    }
    private var pendingQuestion = false

    private func startCounting(_ interface: String) -> Bool {
        countingOn = interface
        let isNew = ledger.connect(at: Date())
        limit.prime(used: ledger.sessionBytes, limit: limitBytes)
        counter.reset()
        tick()
        traffic.start(wifi: network.isWiFi)
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return isNew
    }

    private func stopCounting() {
        guard countingOn != nil else { return }
        tick()
        timer?.invalidate(); timer = nil
        traffic.stop()
        countingOn = nil
        save(ledger, "ledger")
    }

    private func tick() {
        guard let countingOn, let total = InterfaceCounter.total(countingOn) else { return }
        ledger.add(total: counter.update(total), at: Date())
        if limit.shouldAlert(used: ledger.sessionBytes, limit: limitBytes) {
            showCard(.limit(used: ledger.sessionBytes, top: ledger.top(1).first.map { "\($0.name) used \(formatBytes($0.bytes))" }))
        }
        ticks += 1
        if ticks % 6 == 0 { save(ledger, "ledger") }
        statusChanged()
    }

    func startOver() {
        ledger.startOver(at: Date())
        limit = LimitWatcher()
        save(ledger, "ledger")
        statusChanged()
    }

    // MARK: Closing and reopening. Apps are asked to quit, never forced, so they can save first.

    func closeApps() {
        let targets = appsToClose
        guard !targets.isEmpty else { return }
        say("Closing \(targets.map(\.name).joined(separator: ", "))…", seconds: 12)
        targets.forEach { app in app.running.forEach { $0.terminate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self else { return }
            let stillOpen = targets.filter { !$0.running.isEmpty }
            let done = targets.filter { $0.running.isEmpty }
            self.closed = self.closed.filter { old in !targets.contains { $0.bundleID == old.bundleID } } + done
            self.say(stillOpen.isEmpty ? "Closed \(done.count) app\(done.count == 1 ? "" : "s")."
                     : "\(stillOpen.map(\.name).joined(separator: ", ")) didn't close. Check it for unsaved work.", seconds: 10)
        }
    }

    func reopenApps() {
        let targets = closed
        closed = []
        for app in targets where app.running.isEmpty {
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: options)
        }
    }

    func forgetClosed() { closed = [] }

    /// First click asks, second click quits.
    func quit(_ app: MemoryApp) {
        guard confirming == app.path else {
            confirming = app.path
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in if self?.confirming == app.path { self?.confirming = nil } }
            return
        }
        confirming = nil
        let matching = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app.path }
        matching.forEach { $0.terminate() }
        say("Closing \(app.name)…", seconds: 8)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if matching.contains(where: { !$0.isTerminated }) { self?.say("\(app.name) didn't close. Check it for unsaved work.", seconds: 10) }
            self?.refreshMemory()
        }
    }

    // MARK: Memory pressure, checked every 10 seconds; the graph keeps the last 30 minutes

    private func checkPressure() {
        let now = MemoryReader.pressure()
        if pressureTicks % 3 == 0 { history = (history + [PressurePoint(color: now.color, height: now.height)]).suffix(60) }
        pressureTicks += 1
        pressureChanged(now.color)
    }

    func pressureChanged(_ new: Pressure, at now: Date = Date()) {
        if new != pressure { pressure = new; statusChanged() }
        guard redAlert.shouldAlert(new, at: now) else { return }
        readApps { [weak self] in self?.showCard(.memory(Array($0.filter(\.canQuit).prefix(3)))) }
    }

    func showMemory() { tab = .memory; openWindow() }

    // MARK: Memory per app, read only while you look at it or when it turns red

    func popover(open: Bool) { popoverOpen = open; updateMemoryTimer() }

    private func updateMemoryTimer() {
        memoryTimer?.invalidate(); memoryTimer = nil
        guard popoverOpen, tab == .memory else { return }
        refreshMemory()
        memoryTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refreshMemory() }
    }

    private func refreshMemory() {
        readApps { [weak self] in
            self?.memory = MemoryReader.summary()
            self?.memoryApps = Array($0.prefix(6))
        }
    }

    private func readApps(_ done: @escaping ([MemoryApp]) -> Void) {
        let quittable = Set(NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.finder" && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }.compactMap { $0.bundleURL?.path })
        DispatchQueue.global(qos: .userInitiated).async {
            let apps = MemoryReader.apps(quittable: quittable)
            DispatchQueue.main.async { done(apps) }
        }
    }

    // MARK: Settings

    func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let app = SavedApp.at(url.path),
              app.bundleID != Bundle.main.bundleIdentifier, !apps.contains(where: { $0.bundleID == app.bundleID }) else { return }
        apps.append(app)
    }

    func setEnabled(_ app: SavedApp, _ on: Bool) {
        if let index = apps.firstIndex(where: { $0.bundleID == app.bundleID }) { apps[index].enabled = on }
    }

    func setOpensAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { say("macOS didn't allow this: \(error.localizedDescription)", seconds: 10) }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func say(_ text: String, seconds: Double) {
        noteID += 1
        let mine = noteID
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if self?.noteID == mine { self?.note = nil } }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) { if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) } }
    private func load<T: Decodable>(_ key: String) -> T? { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }

    /// Made-up numbers for `--render`, which draws the window to a picture. Nothing is saved or closed.
    static func sample(tab: Tab, hotspot: Bool) -> AppModel {
        let suite = "local.hotspotsaver.preview"
        UserDefaults().removePersistentDomain(forName: suite)
        let model = AppModel(defaults: UserDefaults(suiteName: suite)!)
        model.network = NetworkState(kind: hotspot ? .hotspot : .normal, interface: "en0", lowData: hotspot, gateways: ["172.20.10.1"])
        _ = model.ledger.connect(at: Date())
        model.ledger.add(total: 340_000_000, at: Date())
        for (name, mb) in [("Brave Browser", 212), ("Visual Studio Code", 61), ("Beeper Desktop", 38), ("macOS system", 9), ("WhatsApp", 4)] { model.ledger.add(app: name, bytes: UInt64(mb) * 1_000_000) }
        model.tab = tab
        if !hotspot { model.closed = Array(model.apps.prefix(2)) }
        model.memory = MemoryReader.summary()
        model.memoryApps = Array(MemoryReader.apps(quittable: Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.path })).prefix(6))
        model.pressure = .yellow
        model.memory.pressure = .yellow
        let parts: [(Int, Pressure, Double)] = [(9, .yellow, 0.5), (29, .green, 0.44), (9, .yellow, 0.62), (10, .green, 0.44), (3, .red, 0.85)]
        model.history = parts.flatMap { count, color, height in Array(repeating: PressurePoint(color: color, height: height), count: count) }
        model.confirming = model.memoryApps.dropFirst().first { $0.canQuit }?.path
        return model
    }
}
