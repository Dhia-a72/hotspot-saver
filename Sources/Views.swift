import SwiftUI

struct RootView: View {
    static let size = NSSize(width: 330, height: 490)
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: model.active ? "personalhotspot" : model.network.kind == .offline ? "wifi.slash" : "wifi")
                    .font(.title3).foregroundStyle(model.active ? Color.accentColor : .secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.active ? "On a hotspot" : model.network.kind == .offline ? "Not connected" : "Normal network").font(.headline)
                    Text(model.active ? (model.network.lowData ? "Counting data · Low Data Mode is on" : "Counting data · Low Data Mode is off") : "Not counting data")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker("Section", selection: $model.tab) { ForEach(AppModel.Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            Group {
                switch model.tab {
                case .data: DataView(model: model)
                case .memory: MemoryView(model: model)
                case .settings: SettingsView(model: model)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if let note = model.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(16).frame(width: Self.size.width, height: Self.size.height)
    }
}

struct Bar: View {
    let value: Double
    var color = Color.accentColor
    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: max(4, space.size.width * min(max(value, 0), 1)))
            }
        }.frame(height: 6).accessibilityHidden(true)
    }
}

struct DataView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let used = model.ledger.sessionBytes, over = used >= model.limitBytes, top = model.ledger.top(5)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(formatBytes(used)).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(model.active ? "on this hotspot" : "on the last hotspot").foregroundStyle(.secondary)
            }
            Bar(value: Double(used) / Double(model.limitBytes), color: over ? .orange : .accentColor)
            HStack {
                Text("Today \(formatBytes(model.ledger.today(Date())))")
                Spacer()
                Text("This month \(formatBytes(model.ledger.month(Date())))")
                Spacer()
                Text("Limit \(formatBytes(model.limitBytes))")
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Divider()
            if top.isEmpty {
                Text(model.active ? "Apps will appear here as they use data." : "Nothing counted yet. Join a hotspot to start.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(top, id: \.name) { app in
                    HStack { Text(app.name).lineLimit(1); Spacer(); Text(formatBytes(app.bytes)).monospacedDigit().foregroundStyle(.secondary) }.font(.callout)
                }
            }
            Spacer(minLength: 0)
            if !model.closed.isEmpty {
                Button("Reopen \(model.closed.map(\.name).joined(separator: ", "))") { model.reopenApps() }.lineLimit(1)
            }
            let open = model.appsToClose
            HStack {
                if model.active || model.manual {
                    Button("Close \(open.count) app\(open.count == 1 ? "" : "s")") { model.closeApps() }
                        .disabled(open.isEmpty).help(open.isEmpty ? "None of your chosen apps are open" : open.map(\.name).joined(separator: ", "))
                    Spacer()
                    Button("Start from zero") { model.startOver() }.help("Use this when you switch to another friend's hotspot")
                }
            }
            if model.network.kind == .normal {
                Toggle("Treat this network as a hotspot", isOn: Binding(get: { model.manual }, set: { model.setManual($0) })).toggleStyle(.checkbox).font(.callout)
            }
        }
    }
}

extension Pressure {
    var tint: Color { self == .green ? .green : self == .yellow ? .yellow : .red }
    var text: String {
        switch self {
        case .green: return "Green: enough memory"
        case .yellow: return "Yellow: getting full. Quit an app you don't need."
        case .red: return "Red: almost full. Quit a big app now."
        }
    }
}

/// Memory pressure over the last 30 minutes, newest on the right.
struct PressureGraph: View {
    let history: [PressurePoint]
    var body: some View {
        Canvas { context, size in
            let width = size.width / 60
            for (i, point) in history.enumerated() {
                let height = max(2, size.height * point.height)
                let x = size.width - CGFloat(history.count - i) * width
                context.fill(Path(CGRect(x: x, y: size.height - height, width: width + 0.3, height: height)), with: .color(point.color.tint.opacity(0.75)))
            }
        }
        .background(.quaternary.opacity(0.5)).clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityElement().accessibilityLabel("Memory pressure over the last 30 minutes")
    }
}

struct MemoryView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let m = model.memory
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.1f GB", Double(m.used) / 1_073_741_824)).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(String(format: "of %.0f GB used", Double(m.total) / 1_073_741_824)).foregroundStyle(.secondary)
            }
            Bar(value: Double(m.used) / Double(max(m.total, 1)))
            HStack {
                Text("Swap \(formatMemory(m.swap))").foregroundStyle(.primary).help("Disk space your Mac uses when RAM runs short. It's slower than RAM.")
                Spacer()
                Text("Compressed \(formatMemory(m.compressed))").help("Memory your Mac squeezed to make room")
                Spacer()
                Text("Cached \(formatMemory(m.cached))").help("Files kept ready. macOS frees this by itself when needed.")
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            PressureGraph(history: model.history).frame(height: 38)
            HStack(spacing: 6) {
                Circle().fill(model.pressure.tint).frame(width: 9, height: 9)
                Text(model.pressure.text).font(.callout)
            }
            Divider()
            ForEach(model.memoryApps) { app in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 18, height: 18)
                    Text(app.name).lineLimit(1)
                    Spacer()
                    Text(formatMemory(app.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    Button(model.confirming == app.path ? "Sure?" : "Quit") { model.quit(app) }
                        .controlSize(.small).disabled(!app.canQuit).opacity(app.canQuit ? 1 : 0).frame(width: 52, alignment: .trailing)
                }.font(.callout)
            }
            Spacer(minLength: 0)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Stepper(value: $model.limitMB, in: 100...20000, step: 100) { Text("Warn me every \(formatBytes(model.limitBytes))").monospacedDigit() }
            Divider()
            Text("Offer to close on a hotspot").font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.apps) { app in
                        HStack(spacing: 8) {
                            Toggle(isOn: Binding(get: { app.enabled }, set: { model.setEnabled(app, $0) })) {
                                HStack(spacing: 6) { Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 18, height: 18); Text(app.name).lineLimit(1) }
                            }.toggleStyle(.checkbox)
                            Spacer()
                            Button { model.apps.removeAll { $0.bundleID == app.bundleID } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).accessibilityLabel("Remove \(app.name)")
                        }
                    }
                }
            }.frame(maxHeight: 150)
            Button("Add an app…") { model.addApp() }
            Divider()
            Toggle("Open when I log in", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })).toggleStyle(.checkbox)
            Spacer(minLength: 0)
            HStack { Spacer(); Button("Quit Hotspot Saver") { NSApp.terminate(nil) } }
        }
    }
}

struct CardView: View {
    let card: Card
    let model: AppModel
    let dismiss: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                switch card {
                case .closeApps:
                    Button("Not now", action: dismiss)
                    Button("Close them") { model.closeApps(); dismiss() }.buttonStyle(.borderedProminent)
                case .limit:
                    if !model.appsToClose.isEmpty { Button("Close my apps") { model.closeApps(); dismiss() } }
                    Button("OK", action: dismiss).buttonStyle(.borderedProminent)
                case .memory:
                    Button("OK", action: dismiss)
                    Button("See apps") { dismiss(); model.showMemory() }.buttonStyle(.borderedProminent)
                case .reopen:
                    Button("No") { model.forgetClosed(); dismiss() }
                    Button("Reopen") { model.reopenApps(); dismiss() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16).frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
    }
    private var icon: String {
        switch card { case .closeApps: return "personalhotspot"; case .limit: return "exclamationmark.triangle"; case .reopen: return "wifi"; case .memory: return "memorychip" }
    }
    private var title: String {
        switch card {
        case .closeApps: return "You're on a hotspot"
        case .limit(let used, _): return "\(formatBytes(used)) used on this hotspot"
        case .reopen: return "Back on a normal network"
        case .memory: return "Memory is in the red"
        }
    }
    private var message: String {
        switch card {
        case .closeApps(let apps): return "Close \(names(apps)) to save data?"
        case .limit(_, let top): return top.map { "\($0), the most of any app." } ?? "You've reached the limit you chose."
        case .reopen(let apps): return "Reopen \(names(apps))?"
        case .memory(let apps):
            let list = ListFormatter.localizedString(byJoining: apps.map { "\($0.name) (\(formatMemory($0.bytes)))" })
            return apps.isEmpty ? "Your Mac may slow down. Quit an app you don't need." : "Your Mac may slow down. The biggest apps are \(list). Quit one you don't need."
        }
    }
    private func names(_ apps: [SavedApp]) -> String { ListFormatter.localizedString(byJoining: apps.map(\.name)) }
}
