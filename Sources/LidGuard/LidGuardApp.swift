import AppKit
import LidCore
import ServiceManagement
import SwiftUI

typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) { model.setup() }

    func showSettings() {
        let window: NSWindow
        if let settingsWindow {
            window = settingsWindow
        } else {
            let content = PreferencesView(model: model)
            window = NSWindow(contentViewController: NSHostingController(rootView: content))
            window.title = "LidGuard Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { window.orderFrontRegardless() }
        Task { await model.refresh() }
    }
}

@main
struct LidGuardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        LidGuardScenes(model: delegate.model, showSettings: delegate.showSettings)
    }
}

struct LidGuardScenes: Scene {
    @ObservedObject var model: AppModel
    let showSettings: () -> Void

    var body: some Scene {
        MenuBarExtra {
            Popover(model: model, showSettings: showSettings)
                .task { model.setup(); await model.refresh() }
        } label: {
            Label(menuTitle, systemImage: icon)
        }
        .menuBarExtraStyle(.window)

        .commands {
            CommandGroup(after: .appInfo) {
                Button("Settings…", action: showSettings)
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .appTermination) {
                Button("Quit LidGuard") { Task { await model.stop(.quit); NSApp.terminate(nil) } }
                    .keyboardShortcut("q")
            }
        }
    }

    private var menuTitle: String {
        if model.preferences.statistics, let percent = model.reading.percent { return "\(percent)%" }
        return "LidGuard"
    }

    private var icon: String {
        if model.status.pendingRecovery || model.reading.thermal == .fair || model.reading.thermal?.unsafe == true {
            return "exclamationmark.shield.fill"
        }
        guard model.active else { return "shield" }
        return model.reading.power?.drawingBattery == true ? "shield.lefthalf.filled" : "checkmark.shield.fill"
    }
}

struct Popover: View {
    @ObservedObject var model: AppModel
    let showSettings: () -> Void
    @ViewState(wrappedValue: false) private var durationEditor: Bool
    @ViewState(wrappedValue: 60) private var durationMinutes: Int
    @ViewState(wrappedValue: false) private var schedule: Bool
    @ViewState(wrappedValue: Date().addingTimeInterval(3600)) private var scheduled: Date

    private var accent: Color {
        if model.status.pendingRecovery || model.reading.thermal?.unsafe == true { return .red }
        if model.reading.thermal == .fair || model.reading.power?.drawingBattery == true && model.active { return .orange }
        return model.active ? .mint : .secondary
    }

    private var state: String {
        if model.simulation { return model.active ? "Simulation running" : "Simulation ready" }
        if model.status.pendingRecovery { return "Sleep restoration pending" }
        if model.active { return model.status.overrideEnabled == true ? "Sleep override verified" : "Verifying sleep override" }
        if model.status.overrideEnabled == true { return "External sleep override detected" }
        return "Inactive"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("LidGuard").font(.system(.title3, weight: .semibold))
                    Text(state).font(.caption.weight(.medium)).foregroundStyle(accent)
                }
                Spacer()
                Toggle("Keep awake", isOn: Binding(get: { model.active }, set: { _ in Task { await model.toggle() } }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Keep awake")
                    .disabled(model.busy || (!model.active && !model.ready))
            }

            HStack(spacing: 12) {
                Label(model.reading.percent.map { "\($0)%" } ?? "—", systemImage: "battery.50percent")
                    .help("Battery charge")
                Label(powerLabel, systemImage: "bolt")
                    .help(model.reading.power?.rawValue ?? "Power source unavailable")
                Label(model.reading.thermal?.rawValue ?? "Unknown", systemImage: "thermometer.medium")
                    .help("Thermal condition")
                if let closed = model.reading.lidClosed {
                    Label(closed ? "Closed" : "Open", systemImage: "laptopcomputer")
                        .help("Lid state")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let session = model.session, model.active {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 7) {
                        dataRow("Elapsed", clock(context.date.timeIntervalSince(session.started)))
                        if let end = session.endAt {
                            dataRow("Remaining", clock(end.timeIntervalSince(context.date)))
                        }
                        if let remaining = session.remainingBudget {
                            dataRow("Battery budget left", "\(remaining) pp")
                            dataRow("Battery cutoff", "\(session.cutoff)%")
                        } else {
                            dataRow("Battery reserve", "\(session.cutoff)%")
                        }
                    }
                    .padding(11)
                    .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 9))
                }
            }

            if let message = model.message ?? model.session?.reason?.rawValue {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }

            if !model.ready && !model.active && model.message == nil && !model.simulation {
                Text(model.enrollment)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        if model.active { await model.lockActive() }
                        else { await model.start(lock: true) }
                    }
                } label: {
                    Label("Lock & Keep Awake", systemImage: "lock")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.simulation || model.busy || (!model.active && !model.ready))

                Menu {
                    if model.active {
                        ForEach(model.preferences.presets, id: \.self) { minutes in
                            let action = model.session?.endAt == nil ? "End in" : "Extend by"
                            Button("\(action) \(durationTitle(minutes))") { Task { await model.extend(by: minutes) } }
                        }
                    } else {
                        Button("Unlimited") { Task { await model.start(minutes: 0) } }
                        ForEach(model.preferences.presets, id: \.self) { minutes in
                            Button(durationTitle(minutes)) { Task { await model.start(minutes: minutes) } }
                        }
                        Divider()
                        Button("Custom duration…") { schedule = false; durationEditor = true }
                        Button("Scheduled end…") { schedule = true; durationEditor = true }
                    }
                } label: {
                    Image(systemName: "timer").accessibilityLabel("Session duration")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Session duration")
                .disabled(model.busy || (!model.active && !model.ready))
                .popover(isPresented: $durationEditor, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        if schedule {
                            DatePicker("End at", selection: $scheduled, in: Date()...)
                        } else {
                            Stepper("\(durationMinutes) minutes", value: $durationMinutes, in: 1...1440)
                        }
                        Button("Start Session") {
                            durationEditor = false
                            Task { await model.start(minutes: durationMinutes, scheduled: schedule ? scheduled : nil) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .frame(minWidth: 230)
                }
            }

            Divider()
            HStack {
                if model.active || model.status.pendingRecovery || model.busy {
                    Button(role: .destructive) { Task { await model.stop(.emergency) } } label: {
                        Label("Emergency Stop", systemImage: "stop.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                }
                Spacer()
                Button(action: showSettings) { Label("Settings", systemImage: "gearshape") }
                    .keyboardShortcut(",", modifiers: .command)
                Button {
                    Task { await model.stop(.quit); NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "power").accessibilityLabel("Quit LidGuard")
                }
                .help("Quit LidGuard")
            }
            .controlSize(.small)
        }
        .padding(15)
        .frame(width: 354)
    }

    private var powerLabel: String {
        switch model.reading.power {
        case .external: return "Charger"
        case .battery: return "Battery"
        case .insufficient: return "Discharging"
        case nil: return "Unknown"
        }
    }

    private func dataRow(_ label: String, _ value: String) -> some View {
        LabeledContent(label, value: value).font(.caption.monospacedDigit())
    }

    private func clock(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .hourMinuteSecond))
    }
}

func durationTitle(_ minutes: Int) -> String {
    if minutes == 0 { return "Unlimited" }
    if minutes % 60 != 0 { return "\(minutes) min" }
    return "\(minutes / 60) hr"
}
