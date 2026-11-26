import AppKit
import LidCore
import ServiceManagement
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @ViewState(wrappedValue: false) private var reset: Bool
    @ViewState(wrappedValue: false) private var clear: Bool
    @ViewState(wrappedValue: false) private var enableServices: Bool
    @ViewState(wrappedValue: false) private var disableServices: Bool
    @ViewState(wrappedValue: nil) private var record: HistoryItem?
    @ViewState(wrappedValue: "") private var presets: String
    @ViewState(wrappedValue: false) private var presetError: Bool

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            battery.tabItem { Label("Power", systemImage: "bolt.batteryblock") }
            sessions.tabItem { Label("Sessions", systemImage: "timer") }
            advanced.tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
            diagnostics.tabItem { Label("Diagnostics", systemImage: "stethoscope") }
        }
        .frame(width: 600, height: 480)
        .onChange(of: model.preferences.presets, initial: true) { _, values in
            presets = values.map(String.init).joined(separator: ", ")
        }
    }

    private var general: some View {
        Form {
            Section("App") {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLogin($0) }))
                Toggle("Show battery in the menu bar", isOn: $model.preferences.statistics)
                Picker("Toggle session shortcut", selection: $model.preferences.shortcut) {
                    Text("Disabled").tag("")
                    ForEach(Shortcut.keys.keys.sorted(), id: \.self) { Text("⌥⌘\($0)").tag($0) }
                }
            }
            Section("Notifications") {
                Toggle("Send notifications", isOn: $model.preferences.notifications)
                if model.preferences.notifications {
                    Toggle("Session and power updates", isOn: $model.preferences.routineNotifications)
                    Button("Request Notification Access") { Task { await model.enableNotifications() } }
                    if let message = model.message { Text(message).foregroundStyle(.secondary) }
                }
            }
            Section {
                Button("Reset Preferences…", role: .destructive) { reset = true }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset LidGuard preferences?", isPresented: $reset) {
            Button("Reset Preferences", role: .destructive) { model.preferences = Preferences() }
        }
    }

    private var battery: some View {
        Form {
            Section("Power policy") {
                Picker("Operating mode", selection: $model.preferences.policy.mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                if model.preferences.policy.mode == .custom {
                    Toggle("Require stable external power to start", isOn: $model.preferences.policy.requireAC)
                    Toggle("Continue when drawing from the battery", isOn: $model.preferences.policy.continueOnBattery)
                }
            }
            Section("Battery safety") {
                Stepper(value: $model.preferences.policy.reserve, in: 1...100) {
                    settingLabel("Minimum battery reserve · \(model.preferences.policy.reserve)%",
                                 "Ends the session at this charge level on any power source.")
                }
                if model.preferences.policy.allowsBattery {
                    Stepper(value: $model.preferences.policy.budget, in: 0...100) {
                        settingLabel("Battery allowed per outage · \(model.preferences.policy.budget) pp",
                                     "Limits charge lost in one outage, in percentage points. Zero stops the session when battery draw starts.")
                    }
                }
                if model.active, let session = model.session, session.remainingBudget != nil {
                    LabeledContent("Current session cutoff", value: "\(session.cutoff)%")
                }
            }
            if model.preferences.policy.allowsBattery {
                Section {
                    DisclosureGroup("More battery options") {
                        Stepper(value: $model.preferences.policy.cumulativeBudget, in: 0...100) {
                            settingLabel("Cumulative battery use · \(optional(model.preferences.policy.cumulativeBudget, unit: "pp"))",
                                         "Adds up the charge lost across all outages in the same session.")
                        }
                        Stepper(value: $model.preferences.policy.batteryMinutes, in: 0...1440) {
                            settingLabel("Total time on battery · \(optional(model.preferences.policy.batteryMinutes, unit: "min"))",
                                         "Adds up the minutes spent on battery across all outages in the same session.")
                        }
                        Toggle(isOn: $model.preferences.policy.lowPower) {
                            settingLabel("Low Power Mode while on battery",
                                         "Turns on macOS Low Power Mode during battery use and restores your previous setting afterward.")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var sessions: some View {
        Form {
            Section("Defaults") {
                Stepper("Default duration   \(durationTitle(model.preferences.defaultMinutes))", value: $model.preferences.defaultMinutes, in: 0...1440)
                Toggle("End the session when the lid opens", isOn: $model.preferences.policy.endOnOpen)
            }
            Section("Duration presets") {
                TextField("Preset minutes", text: $presets)
                Button("Save Presets") {
                    let values = presets.split(separator: ",", omittingEmptySubsequences: false)
                        .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    guard values.count == presets.split(separator: ",", omittingEmptySubsequences: false).count,
                          !values.isEmpty, values.count <= 10, values.allSatisfy({ (1...1440).contains($0) })
                    else { presetError = true; return }
                    model.preferences.presets = Set(values).sorted()
                }
            }
        }
        .formStyle(.grouped)
        .alert("Enter up to ten comma-separated durations from 1 to 1,440 minutes.", isPresented: $presetError) {
            Button("OK", role: .cancel) {}
        }
    }

    private var advanced: some View {
        Form {
            Section("Closed-lid services") {
                LabeledContent("Status", value: model.enrollment)
                if model.canEnroll {
                    if model.servicesAwaitingApproval {
                        Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                    } else if !model.servicesEnabled {
                        Button("Enable Closed-Lid Services…") { enableServices = true }.disabled(model.active)
                    }
                    if model.servicesEnabled || model.servicesAwaitingApproval {
                        Button("Stop and Remove Services…", role: .destructive) { disableServices = true }
                            .disabled(model.busy)
                    }
                }
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
            }
            Section("Simulation") {
                Toggle("Simulate sessions without changing system settings", isOn: $model.simulation)
                    .disabled(model.active || model.busy || model.status.pendingRecovery)
                if model.simulation {
                    Stepper("Battery   \(model.simulationBattery)%", value: $model.simulationBattery, in: 0...100)
                    Picker("Power", selection: $model.simulationPower) {
                        ForEach([Power.external, .battery, .insufficient], id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Thermal", selection: $model.simulationThermal) {
                        ForEach([Thermal.nominal, .fair, .serious, .critical], id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Lid closed", isOn: $model.simulationLid)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Enable the closed-lid helper and watchdog?", isPresented: $enableServices) {
            Button("Register Services") { Task { await model.install() } }
        } message: {
            Text("macOS requires administrator approval. Verify closed-lid behavior on your Mac before relying on it.")
        }
        .confirmationDialog("Stop sessions and unregister both privileged services?", isPresented: $disableServices) {
            Button("Stop and Remove Services", role: .destructive) { Task { await model.uninstall() } }
        }
    }

    private var diagnostics: some View {
        Form {
            Section("System status") {
                LabeledContent("Sleep override", value: model.status.overrideEnabled.map { $0 ? "Enabled" : "Disabled" } ?? "Unavailable")
                LabeledContent("Watchdog", value: model.status.watchdogReady ? "Responding" : "Unavailable")
                LabeledContent("Thermal condition", value: model.reading.thermal?.rawValue ?? "Unavailable")
                    .help("At Serious or Critical, LidGuard ends the session and requests sleep. Keep your Mac adequately ventilated.")
                if model.status.pendingRecovery || model.status.recovery != nil {
                    LabeledContent("Recovery", value: model.status.pendingRecovery ? "Pending" : model.status.recovery ?? "")
                }
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
                HStack {
                    Button("Refresh") { Task { await model.refresh() } }
                    Button("Export Diagnostics…") { model.export() }
                }
            }
            Section("Session history") {
                Stepper("Retain history for \(model.preferences.historyDays) days", value: $model.preferences.historyDays, in: 1...365)
                if model.history.isEmpty { Text("No completed sessions.").foregroundStyle(.secondary) }
                ForEach(model.history) { item in
                    Button {
                        record = item
                    } label: {
                        LabeledContent(item.session.started.formatted(date: .abbreviated, time: .shortened),
                                       value: item.session.reason?.rawValue ?? "")
                    }
                    .buttonStyle(.plain)
                }
                if !model.history.isEmpty {
                    Button("Clear History…", role: .destructive) { clear = true }
                }
            }
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Permanently clear local session history?", isPresented: $clear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
        }
        .sheet(item: $record) { item in
            VStack(alignment: .leading, spacing: 10) {
                Text(item.session.reason?.rawValue ?? "Session").font(.title3.weight(.semibold))
                Text("\(item.session.simulated ? "Simulation · " : "")\(item.session.startBattery)% → \(item.session.reading.percent.map { "\($0)%" } ?? "unknown") · \(item.session.totalConsumption) pp consumed")
                if let end = item.session.ended {
                    Text(Duration.seconds(end.timeIntervalSince(item.session.started)).formatted(.time(pattern: .hourMinuteSecond)))
                        .monospacedDigit()
                }
                if let error = item.error { Text(error).foregroundStyle(.secondary) }
                List(item.session.events) { event in
                    LabeledContent(event.date.formatted(date: .omitted, time: .standard), value: event.message)
                }
                Button("Done") { record = nil }.keyboardShortcut(.defaultAction)
            }
            .padding()
            .frame(width: 495, height: 350)
        }
    }

    private func optional(_ value: Int, unit: String) -> String {
        value == 0 ? "Off" : "\(value) \(unit)"
    }

    private func settingLabel(_ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
