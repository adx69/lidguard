import Foundation

public protocol SleepSettings {
    func overrideEnabled() throws -> Bool
    func setOverride(_ enabled: Bool) throws
    func batteryLowPower() throws -> Int
    func setBatteryLowPower(_ value: Int) throws
    func requestSleep() throws
}

public struct Lease: Codable, Equatable {
    public static let duration: TimeInterval = 16
    public var id: UUID
    public var boot: String
    public var expires: TimeInterval
    public var previousOverride = false
    public var previousLowPower: Int?
    public var ending: Stop?

    public init(id: UUID, boot: String, tick: TimeInterval) {
        self.id = id
        self.boot = boot
        expires = tick + Self.duration
    }

    public func valid(boot: String, tick: TimeInterval) -> Bool {
        ending == nil && self.boot == boot && tick < expires
    }
}

public struct SleepTransaction {
    public let settings: any SleepSettings
    public init(_ settings: any SleepSettings) { self.settings = settings }

    public func activate() throws {
        guard try !settings.overrideEnabled() else { throw Stop.conflict }
        try settings.setOverride(true)
        guard try settings.overrideEnabled() else { throw Stop.operation }
    }

    public func restoreLowPower(_ lease: inout Lease) throws {
        guard let previous = lease.previousLowPower else { return }
        if try settings.batteryLowPower() == 1 {
            try settings.setBatteryLowPower(previous)
            guard try settings.batteryLowPower() == previous else { throw Stop.operation }
        }
        lease.previousLowPower = nil
    }

    public func restore(_ lease: inout Lease, requestSleep: Bool = false) throws {
        do {
            if try settings.overrideEnabled() != lease.previousOverride {
                try settings.setOverride(lease.previousOverride)
                guard try settings.overrideEnabled() == lease.previousOverride else { throw Stop.operation }
            }
            try restoreLowPower(&lease)
        } catch {
            if requestSleep { try? settings.requestSleep() }
            throw error
        }
        if requestSleep { try settings.requestSleep() }
    }
}
