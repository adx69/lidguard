import Foundation
import IOKit
import IOKit.ps
import LidCore
import Darwin

public protocol ReadingProvider {
    func read() -> Reading
}

public final class Hardware: ReadingProvider {
    private var priorACPercent: Int?
    private var drainingOnAC = false
    public init() {}

    public static var tick: TimeInterval {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(mach_continuous_time()) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    public static func registryValue(_ node: String, _ key: String) -> Any? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(node))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    public func read() -> Reading {
        let thermal: Thermal?
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = nil
        }
        let lid = Self.registryValue("IOPMrootDomain", "AppleClamshellState") as? Bool
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [AnyObject],
              let internalBattery = sources.lazy.compactMap({
                  IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any]
              }).first(where: {
                  ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
              }),
              let current = internalBattery[kIOPSCurrentCapacityKey] as? Int,
              let max = internalBattery[kIOPSMaxCapacityKey] as? Int, max > 0, (0...max).contains(current),
              let provider = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        else { return Reading(nil, nil, thermal, lid) }

        let percent = Int((100 * Double(current) / Double(max)).rounded(.down))
        switch provider {
        case kIOPMACPowerKey, kIOPMUPSPowerKey:
            let rawDraw = (Self.registryValue("AppleSmartBattery", "Amperage") as? NSNumber)?.int64Value
            // The registry exposes signed current through an unsigned number on some models.
            // Track falling charge as a fallback when current data is missing.
            if let priorACPercent, percent != priorACPercent {
                drainingOnAC = percent < priorACPercent
            }
            if let rawDraw, rawDraw >= 0, percent == priorACPercent { drainingOnAC = false }
            priorACPercent = percent
            return Reading(percent, drainingOnAC || (rawDraw ?? 0) < -100 ? .insufficient : .external, thermal, lid)
        case kIOPMBatteryPowerKey:
            priorACPercent = nil
            drainingOnAC = false
            return Reading(percent, .battery, thermal, lid)
        default:
            return Reading(percent, nil, thermal, lid)
        }
    }
}

private func powerChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<HardwareEvents>.fromOpaque(context).takeUnretainedValue().changed()
}

// Instantiate and release on the same run loop.
public final class HardwareEvents {
    private var source: CFRunLoopSource?
    private var thermalObserver: NSObjectProtocol?
    private let runLoop = CFRunLoopGetCurrent()
    fileprivate let changed: () -> Void
    public var ready: Bool { source != nil && thermalObserver != nil }

    public init(changed: @escaping () -> Void) {
        self.changed = changed
        source = IOPSNotificationCreateRunLoopSource(powerChanged, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(runLoop, source, .commonModes) }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in changed() }
    }

    deinit {
        if let source { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
    }
}

public struct SystemSleep: SleepSettings {
    public init() {}

    public func overrideEnabled() throws -> Bool {
        guard let enabled = Hardware.registryValue("IOPMrootDomain", "SleepDisabled") as? Bool else { throw Stop.monitoring }
        return enabled
    }

    public func setOverride(_ enabled: Bool) throws {
        _ = try pmset(["-a", "disablesleep", enabled ? "1" : "0"])
        let deadline = Hardware.tick + 0.75
        repeat {
            if (try? overrideEnabled()) == enabled { return }
            Thread.sleep(forTimeInterval: 0.05)
        } while Hardware.tick < deadline
        throw Stop.operation
    }

    public func batteryLowPower() throws -> Int {
        let profiles = try pmset(["-g", "custom"])
        guard let mode = Self.batteryLowPower(in: profiles) else { throw Stop.operation }
        return mode
    }

    public static func batteryLowPower(in profiles: String) -> Int? {
        var isBattery = false
        for line in profiles.split(separator: "\n") {
            if line.hasSuffix(":") { isBattery = line.trimmingCharacters(in: .whitespaces) == "Battery Power:" }
            guard isBattery else { continue }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            if parts.count == 2 && parts[0] == "lowpowermode", let mode = Int(parts[1]), (0...1).contains(mode) {
                return mode
            }
        }
        return nil
    }

    public func setBatteryLowPower(_ value: Int) throws {
        guard (0...1).contains(value) else { throw Stop.invalid }
        _ = try pmset(["-b", "lowpowermode", String(value)])
    }

    public func requestSleep() throws { _ = try pmset(["sleepnow"]) }

    package static func stopStalledHelper() throws {
        _ = try run("/bin/launchctl", ["kill", "SIGKILL", "system/" + Services.helper])
    }

    private func pmset(_ arguments: [String]) throws -> String {
        try Self.run("/usr/bin/pmset", arguments)
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let task = Process()
        let output = Pipe()
        let done = DispatchSemaphore(value: 0)
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { _ in done.signal() }
        do { try task.run() } catch { throw Stop.operation }
        if done.wait(timeout: .now() + 2) == .timedOut {
            if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            _ = done.wait(timeout: .now() + 1)
            throw Stop.operation
        }
        guard task.terminationStatus == 0 else { throw Stop.operation }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
