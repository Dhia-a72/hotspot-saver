import AppKit
import SwiftUI

/// Lets the first click on a card count, without taking you out of the app you're in.
final class CardHost: NSHostingView<CardView> { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = AppModel()
    private var item: NSStatusItem!
    private var popover: NSPopover?
    private var clicks: Any?
    private var switches: NSObjectProtocol?
    private var card: NSPanel?
    private var cardTimer: Timer?
    private var current: Card?
    private var waiting: Card?
    private var iconIsRed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let twins = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current }
        if !twins.isEmpty { NSApp.terminate(nil); return }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        model.statusChanged = { [weak self] in self?.updateIcon() }
        model.showCard = { [weak self] in self?.receive($0) }
        model.openWindow = { [weak self] in if self?.popover == nil { self?.toggle() } }
        updateIcon()
        model.start()
        // Opens the window and steps through its tabs, for checking its position without clicks.
        if CommandLine.arguments.contains("--open-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.toggle() }
            for (step, tab) in [AppModel.Tab.memory, .settings].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3 + 2 * Double(step)) { [weak self] in self?.model.tab = tab }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) { if item != nil { model.shutDown() } }

    private func updateIcon() {
        guard let button = item?.button else { return }
        let title = model.active ? " " + formatBytes(model.ledger.sessionBytes) : "", red = model.pressure == .red
        if button.title != title || button.image == nil || red != iconIsRed {
            button.title = title
            iconIsRed = red
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
            button.image = red
                ? NSImage(systemSymbolName: "memorychip.fill", accessibilityDescription: "Hotspot Saver, memory is in the red")?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
                : NSImage(systemSymbolName: model.active ? "personalhotspot" : "wifi.circle", accessibilityDescription: "Hotspot Saver")
        }
    }

    // The window is built when it opens and released when it closes, to save memory.
    @objc private func toggle() {
        if let popover { popover.performClose(nil); return }
        guard let button = item.button else { return }
        let popover = NSPopover()
        // Closed by the two watchers below. The automatic kind also closes by itself when
        // macOS keeps another app in front, for example after opening it from a card.
        popover.behavior = .applicationDefined
        popover.delegate = self
        let content = NSHostingController(rootView: RootView(model: model))
        // Fix the size before showing. Otherwise the popover is placed first and
        // grows afterwards, which pushes its top off the screen.
        content.sizingOptions = []
        popover.contentViewController = content
        popover.contentSize = RootView.size
        self.popover = popover
        model.popover(open: true)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // A click on our own icon is handled by toggle().
            if let icon = self?.item.button?.window?.frame, icon.contains(NSEvent.mouseLocation) { return }
            self?.popover?.performClose(nil)
        }
        switches = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app != .current { self?.popover?.performClose(nil) }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        model.popover(open: false)
        if let clicks { NSEvent.removeMonitor(clicks) }
        if let switches { NSWorkspace.shared.notificationCenter.removeObserver(switches) }
        clicks = nil; switches = nil
        popover?.contentViewController = nil
        popover = nil
    }

    /// The memory card goes first; a hotspot question waits for it instead of being lost.
    private func receive(_ new: Card?) {
        guard let new else {
            if waiting?.isMemory == false { waiting = nil }
            if current?.isMemory == false { dismiss() }
            return
        }
        if let current, current.isMemory != new.isMemory {
            waiting = new.isMemory ? current : new
            if new.isMemory { show(new) }
        } else { show(new) }
    }

    private func dismiss() {
        let next = waiting
        waiting = nil
        show(next)
    }

    private func show(_ new: Card?) {
        current = new
        cardTimer?.invalidate()
        card?.orderOut(nil)
        card = nil
        guard let new, let screen = NSScreen.main else { return }
        let host = CardHost(rootView: CardView(card: new, model: model) { [weak self] in self?.dismiss() })
        let size = host.fittingSize
        let panel = NSPanel(contentRect: NSRect(x: screen.visibleFrame.maxX - size.width - 16, y: screen.visibleFrame.maxY - size.height - 12, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        panel.orderFrontRegardless()
        card = panel
        cardTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { [weak self] _ in self?.dismiss() }
    }
}

/// `HotspotSaver --render <folder>` draws every screen to a picture, to check the design.
func render(to folder: String) {
    func draw<V: View>(_ view: V, _ name: String, dark: Bool) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
    for tab in AppModel.Tab.allCases { draw(RootView(model: .sample(tab: tab, hotspot: true)), tab.rawValue, dark: tab == .memory) }
    let normal = AppModel.sample(tab: .data, hotspot: false)
    draw(RootView(model: normal), "Data-normal", dark: false)
    draw(CardView(card: .closeApps(normal.apps), model: normal, dismiss: {}), "Card-close", dark: false)
    draw(CardView(card: .limit(used: 512_000_000, top: "Brave Browser used 310 MB"), model: normal, dismiss: {}), "Card-limit", dark: true)
    draw(CardView(card: .reopen(Array(normal.apps.prefix(2))), model: normal, dismiss: {}), "Card-reopen", dark: false)
    draw(CardView(card: .memory(Array(normal.memoryApps.prefix(3))), model: normal, dismiss: {}), "Card-memory", dark: true)
}

AppTraffic.becomeToolIfAsked()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let flag = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.count > flag + 1 {
    render(to: CommandLine.arguments[flag + 1])
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
app.run()
