import AppKit
import Foundation
import LidCore
import LidSystem
import OSLog
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct Preferences: Codable, Equatable {
    var policy = Policy()
    var defaultMinutes = 0
    var presets = [30, 60, 120, 240, 480]
    var notifications = true
    var routineNotifications = true
    var statistics = false
    var shortcut = "K"
    var historyDays = 30
}

struct HistoryItem: Codable, Identifiable {
    let session: Session
    let overrideEnabled: Bool?
    let watchdogReady: Bool
    let pendingRecovery: Bool
    let recovery: String?
    let error: String?
    var id: UUID { session.id }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var preferences = Preferences() {
        didSet {
            guard oldValue != preferences else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(preferences), forKey: "preferences")
            if oldValue.shortcut != preferences.shortcut { configureShortcut() }
            if oldValue.historyDays != preferences.historyDays { prune() }
            if oldValue.policy != preferences.policy { Task { await refresh() } }
        }
    }
    @Published var simulation = false { didSet { refreshReading() } }
    @Published var simulationBattery = 70 { didSet { refreshReading() } }
    @Published var simulationPower: Power = .external { didSet { refreshReading() } }
    @Published var simulationThermal: Thermal = .nominal { didSet { refreshReading() } }
    @Published var simulationLid = false { didSet { refreshReading() } }
    @Published var reading = Reading(nil, nil, nil)
    @Published var session: Session?
    @Published var status = Status()
    @Published var history: [HistoryItem] = []
    @Published var message: String?
    @Published var busy = false
    @Published var enrollment = ""
    @Published var launchAtLogin = false
    @Published private(set) var canEnroll = false
    @Published private(set) var servicesAwaitingApproval = false

    private let hardware = Hardware()
    private let helper = HelperClient()
    private let logger = Logger(subsystem: "com.lidguard", category: "app")
    private var events: HardwareEvents?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var shortcut: Shortcut?
    private var seen: Set<UUID> = []
    private var recoverySeen: String? = UserDefaults.standard.string(forKey: "lastRecovery")
    private var started = false
    private var lastPulse: TimeInterval = 0
    private var readHistory = false
    private var pendingStart: UUID?
    private var operationRevision = 0
    private var archived: Set<UUID> = []
    private var statusRefresh: Task<Void, Never>?
    private(set) var servicesEnabled = false
    private var interrupted: Session?
    private var historyURL: URL {
        URL.applicationSupportDirectory.appending(path: "LidGuard/history.json")
    }
    private var checkpointURL: URL { historyURL.deletingLastPathComponent().appending(path: "session.json") }

    var active: Bool { session?.reason == nil && session != nil }
    var ready: Bool { simulation || (servicesEnabled && status.watchdogReady && status.overrideEnabled == false && !status.pendingRecovery) }

    func setup() {
        guard !started else { return }
        started = true
        if let data = UserDefaults.standard.data(forKey: "preferences"),
           let saved = try? JSONDecoder().decode(Preferences.self, from: data) { preferences = saved }
        if let data = try? Data(contentsOf: historyURL),
           let items = try? JSONDecoder().decode([HistoryItem].self, from: data) { history = items }
        if let data = try? Data(contentsOf: checkpointURL) {
            interrupted = try? JSONDecoder().decode(Session.self, from: data)
        }
        archived = Set(history.map(\.id))
        readHistory = true
        prune()
        shortcut = Shortcut { [weak self] in Task { @MainActor in await self?.toggle() } }
        configureShortcut()
        events = HardwareEvents { [weak self] in Task { @MainActor in self?.refreshReading() } }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, reason) in [(NSWorkspace.willSleepNotification, Stop.systemSleep),
                               (NSWorkspace.willPowerOffNotification, Stop.logout)] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.stop(reason) }
            })
        }
        let timer = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshReading()
        Task { await refresh() }
    }

    private func configureShortcut() {
        if shortcut?.configure(preferences.shortcut) == false { message = "The keyboard shortcut is unavailable." }
    }

    private func refreshReading() {
        reading = simulation ? Reading(simulationBattery, simulationPower, simulationThermal, simulationLid) : hardware.read()
        if var current = session, current.simulated, current.reason == nil {
            current.advance(reading, now: Date(), tick: Hardware.tick)
            consume(current)
        }
    }

    private func tick() async {
        if simulation { refreshReading(); return }
        guard active || (servicesEnabled && !status.watchdogReady) || status.pendingRecovery else { return }
        guard Hardware.tick - lastPulse >= 3 else { return }
        await refresh()
    }

    private func updateEnrollment() {
        let local = Enrollment.local
        let eligible = !local && Enrollment.canInstall
        let serviceState = (Enrollment.helper.status, Enrollment.watchdog.status)
        let awaitingApproval = !local && (serviceState.0 == .requiresApproval || serviceState.1 == .requiresApproval)
        servicesEnabled = local || (serviceState.0 == .enabled && serviceState.1 == .enabled)
        if canEnroll != eligible { canEnroll = eligible }
        if servicesAwaitingApproval != awaitingApproval { servicesAwaitingApproval = awaitingApproval }
        let summary: String
        if local { summary = "Local administrator installation" }
        else if servicesEnabled { summary = "Helper and watchdog enabled" }
        else if awaitingApproval { summary = "Approval required in System Settings" }
        else { summary = "Closed-lid services disabled" }
        if enrollment != summary { enrollment = summary }
        let loginEnabled = SMAppService.mainApp.status == .enabled
        if launchAtLogin != loginEnabled { launchAtLogin = loginEnabled }
    }

    func refresh(endAt: Date? = nil, extend: Bool = false) async {
        while let statusRefresh {
            await statusRefresh.value
            if !extend { return }
        }
        guard !busy else { return }
        let task = Task {
            await performRefresh(endAt: endAt, extend: extend)
            statusRefresh = nil
        }
        statusRefresh = task
        await task.value
    }

    private func performRefresh(endAt: Date?, extend: Bool) async {
        updateEnrollment()
        refreshReading()
        if simulation {
            if var current = session, active {
                do {
                    try current.update(preferences.policy, endAt: extend ? endAt : current.endAt, now: Date(), tick: Hardware.tick)
                    consume(current)
                } catch { report(error) }
            }
            return
        }
        guard servicesEnabled else {
            helper.disconnect()
            let enabled = try? SystemSleep().overrideEnabled()
            status = Status(overrideEnabled: enabled, pendingRecovery: (active || status.pendingRecovery) && enabled != false)
            if active { endLocally(.watchdog) }
            if enabled == false { archiveInterrupted() }
            return
        }
        let revision = operationRevision
        defer { lastPulse = Hardware.tick }
        do {
            if let current = session, active {
                let data = try JSONEncoder().encode(Update(id: current.id, policy: preferences.policy, endAt: extend ? endAt : current.endAt))
                let snapshot = try await helper.send { $0.heartbeat(data, reply: $1) }
                guard revision == operationRevision else { return }
                accept(snapshot)
                if status.session == nil { endLocally(.watchdog) }
            } else {
                let snapshot = try await helper.send { $0.inspect($1) }
                guard revision == operationRevision else { return }
                accept(snapshot)
            }
        } catch {
            guard revision == operationRevision else { return }
            status.watchdogReady = false
            if active {
                status.pendingRecovery = true
                endLocally(.watchdog)
            }
            report(error)
        }
    }

    func toggle() async {
        if active { await stop(.manual) }
        else { await start() }
    }

    func start(minutes: Int? = nil, scheduled: Date? = nil, lock: Bool = false) async {
        guard !active, !busy else { return }
        busy = true
        defer { busy = false; lastPulse = Hardware.tick }
        message = nil
        if !simulation && !Enrollment.enabled { report(Stop.permission); return }
        let minutes = minutes ?? preferences.defaultMinutes
        let end = scheduled ?? (minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil)
        let request = Request(policy: preferences.policy, endAt: end)
        pendingStart = request.id
        defer { pendingStart = nil }
        await statusRefresh?.value
        guard pendingStart == request.id else { return }
        do {
            if simulation {
                refreshReading()
                consume(try Session(request: request, reading: reading, now: Date(), tick: Hardware.tick, simulated: true))
                return
            }
            guard events?.ready == true else { throw Stop.monitoring }
            _ = try Session(request: request, reading: hardware.read(), now: Date(), tick: Hardware.tick, simulated: false)
            if lock { try await ScreenLock.lock() }
            guard pendingStart == request.id else { return }
            let data = try JSONEncoder().encode(request)
            let result = try await helper.send { $0.start(data, reply: $1) }
            guard pendingStart == request.id else { return }
            if lock, result.session?.id == request.id, result.session?.reason == nil, !ScreenLock.verified {
                let stop = try JSONEncoder().encode(StopRequest(id: request.id, reason: .lock))
                accept(try await helper.send { $0.stop(stop, reply: $1) })
                throw Stop.lock
            }
            accept(result)
            if result.session?.id != request.id, result.error == nil { throw Stop.operation }
        } catch {
            report(error)
        }
    }

    func lockActive() async {
        guard active, !simulation, !busy else { return }
        do { try await ScreenLock.lock() }
        catch { report(error); await stop(.lock) }
    }

    func stop(_ reason: Stop) async {
        pendingStart = nil
        if busy && reason != .emergency {
            if reason == .systemSleep || reason == .logout { helper.disconnect() }
            return
        }
        if simulation || session?.simulated == true { endLocally(reason); return }
        if !Enrollment.enabled { if active { helper.disconnect(); endLocally(reason) }; return }
        if reason == .emergency && (busy || statusRefresh != nil) {
            operationRevision += 1
            helper.disconnect()
            status.pendingRecovery = true
            endLocally(reason)
            return
        }
        guard active || reason == .emergency else { return }
        busy = true
        defer { busy = false }
        await statusRefresh?.value
        do {
            let data = try JSONEncoder().encode(StopRequest(id: session?.id, reason: reason))
            accept(try await helper.send { $0.stop(data, reply: $1) })
            if active {
                helper.disconnect()
                status.pendingRecovery = true
                endLocally(reason)
            }
        } catch {
            status.pendingRecovery = true
            if active { endLocally(reason) }
            report(error)
        }
    }

    func extend(by minutes: Int) async {
        guard let session, active else { return }
        await refresh(endAt: max(Date(), session.endAt ?? Date()).addingTimeInterval(Double(minutes) * 60), extend: true)
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { report(error) }
        updateEnrollment()
    }

    func install() async {
        do { try Enrollment.install() } catch { report(error) }
        await refresh()
    }

    func uninstall() async {
        guard !Enrollment.local else {
            reportMessage("Use sudo scripts/local-install.sh uninstall.")
            return
        }
        guard !simulation else {
            reportMessage("Exit simulation before removing real services.")
            return
        }
        await stop(.emergency)
        await refresh()
        do {
            guard !active, !status.pendingRecovery,
                  status.overrideEnabled == false || (try? SystemSleep().overrideEnabled()) == false else {
                throw Stop.operation
            }
            try Enrollment.uninstall()
            if launchAtLogin { setLogin(false) }
            helper.disconnect()
            await refresh()
        } catch { report(error) }
    }

    func enableNotifications() async {
        do {
            if !(try await Alerts.authorize()) { message = "Notifications are disabled in System Settings." }
        } catch { report(error) }
    }

    private func accept(_ snapshot: Status) {
        status = snapshot
        if let error = snapshot.error { reportMessage(error) }
        if let recovery = snapshot.recovery, recovery != recoverySeen {
            recoverySeen = recovery
            UserDefaults.standard.set(recovery, forKey: "lastRecovery")
            message = recovery
            if preferences.notifications { Alerts.send(SessionEvent(Date(), .recovery, recovery)) }
        }
        if let current = snapshot.session, current.id == session?.id || current.id == pendingStart || current.id == interrupted?.id && current.reason != nil {
            consume(current)
        } else if !snapshot.pendingRecovery, snapshot.overrideEnabled == false {
            archiveInterrupted()
        }
    }

    private func consume(_ current: Session) {
        let previous = session
        if session?.id != current.id { seen.removeAll() }
        session = current
        for event in current.events where seen.insert(event.id).inserted {
            guard preferences.notifications, !current.simulated else { continue }
            switch event.kind {
            case .thermalWarning, .budgetWarning, .recovery: Alerts.send(event)
            case .ended:
                if preferences.routineNotifications || ![.manual, .quit, .logout].contains(current.reason) { Alerts.send(event) }
            case .started, .powerLost, .powerRestored, .powerChanged:
                if preferences.routineNotifications { Alerts.send(event) }
            default: break
            }
        }
        if current.reason != nil, archived.insert(current.id).inserted {
            history.insert(HistoryItem(session: current, overrideEnabled: current.simulated ? nil : status.overrideEnabled,
                                       watchdogReady: status.watchdogReady, pendingRecovery: status.pendingRecovery,
                                       recovery: status.recovery, error: status.error), at: 0)
            prune(save: true)
        }
        if !current.simulated {
            if current.reason != nil {
                interrupted = nil
                if FileManager.default.fileExists(atPath: checkpointURL.path) {
                    do { try FileManager.default.removeItem(at: checkpointURL) }
                    catch { report(error) }
                }
            } else if previous?.id != current.id || previous?.events.last != current.events.last || previous?.reading != current.reading {
                do { try write(current, to: checkpointURL) }
                catch { report(error) }
            }
        }
    }

    private func archiveInterrupted() {
        guard var interrupted, !active else { return }
        interrupted.end(.recovery, at: Date())
        consume(interrupted)
    }

    private func endLocally(_ reason: Stop) {
        guard var current = session, active else { return }
        current.end(reason, at: Date())
        consume(current)
    }

    func clearHistory() {
        history.removeAll()
        persist()
    }

    private func prune(save: Bool = false) {
        guard readHistory else { return }
        let previousCount = history.count
        let cutoff = Date().addingTimeInterval(-Double(preferences.historyDays) * 86_400)
        history = Array(history.filter { ($0.session.ended ?? $0.session.started) >= cutoff }.prefix(500))
        if save || history.count != previousCount { persist() }
    }

    private func persist() {
        do { try write(history, to: historyURL) }
        catch { report(error) }
    }

    private func write<T: Encodable>(_ value: T, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }

    func export() {
        struct Export: Encodable {
            let os: String
            let status: Status
            let reading: Reading
            let preferences: Preferences
            let history: [HistoryItem]
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "LidGuard Diagnostics.json"
        panel.allowedContentTypes = [.json]
        panel.begin { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let report = Export(os: ProcessInfo.processInfo.operatingSystemVersionString, status: status,
                                    reading: reading, preferences: preferences, history: history)
                try encoder.encode(report).write(to: url, options: .atomic)
            } catch { self.report(error) }
        }
    }

    private func report(_ error: any Error) { reportMessage(error.localizedDescription) }

    private func reportMessage(_ detail: String) {
        guard message != detail else { return }
        message = detail
        logger.error("\(detail, privacy: .public)")
        if preferences.notifications && started { Alerts.send(SessionEvent(Date(), .recovery, detail)) }
    }
}
