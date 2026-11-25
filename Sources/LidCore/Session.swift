import Foundation

public enum Mode: String, Codable, CaseIterable, Identifiable {
    case pluggedIn = "Plugged-in only"
    case outage = "Power outage protection"
    case battery = "Battery mode"
    case custom = "Custom"
    public var id: Self { self }
}

public struct Policy: Codable, Equatable {
    public var mode = Mode.outage
    public var reserve = 30
    public var budget = 10
    public var requireAC = true
    public var continueOnBattery = true
    public var cumulativeBudget = 0
    public var batteryMinutes = 0
    public var lowPower = false
    public var endOnOpen = false

    public init() {}

    public var requiresExternal: Bool {
        switch mode {
        case .pluggedIn, .outage: return true
        case .battery: return false
        case .custom: return requireAC
        }
    }

    public var allowsBattery: Bool {
        switch mode {
        case .pluggedIn: return false
        case .outage, .battery: return true
        case .custom: return continueOnBattery
        }
    }

    public var valid: Bool {
        (1...100).contains(reserve) && (0...100).contains(budget)
        && (0...100).contains(cumulativeBudget) && (0...1440).contains(batteryMinutes)
    }
}

public enum Power: String, Codable {
    case external = "External power"
    case battery = "Battery"
    case insufficient = "External power · battery discharging"
    public var drawingBattery: Bool { self != .external }
}

public enum Thermal: String, Codable {
    case nominal = "Nominal", fair = "Fair", serious = "Serious", critical = "Critical"
    public var unsafe: Bool { self == .serious || self == .critical }
}

public struct Reading: Codable, Equatable {
    public var percent: Int?
    public var power: Power?
    public var thermal: Thermal?
    public var lidClosed: Bool?
    public init(_ percent: Int?, _ power: Power?, _ thermal: Thermal?, _ lidClosed: Bool? = nil) {
        self.percent = percent
        self.power = power
        self.thermal = thermal
        self.lidClosed = lidClosed
    }
}

public enum Stop: String, Codable, Error, LocalizedError {
    case manual = "Stopped manually", emergency = "Emergency stop", expired = "Session timer expired"
    case reserve = "Minimum battery reserve reached", budget = "Battery budget exhausted"
    case cumulative = "Cumulative battery budget exhausted", batteryTime = "Battery time limit reached"
    case disconnected = "Stable external power is required", thermal = "Thermal shutdown"
    case monitoring = "Essential monitoring unavailable", lid = "Lid opened"
    case watchdog = "Session lease expired", recovery = "Interrupted session recovered"
    case conflict = "Sleep override conflict", operation = "Sleep setting operation failed"
    case quit = "App quit", logout = "User logged out or switched", systemSleep = "System requested sleep"
    case invalid = "Invalid session settings", permission = "Helper authorization unavailable"
    case lock = "Screen lock could not be verified"
    public var errorDescription: String? { rawValue }
}

public enum EventKind: String, Codable {
    case started, ended, powerLost, powerRestored, powerChanged, budgetWarning
    case thermalWarning, thermalChanged, settingsChanged, recovery
}

public struct SessionEvent: Codable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public let kind: EventKind
    public let message: String

    public init(_ date: Date, _ kind: EventKind, _ message: String) {
        id = UUID()
        self.date = date
        self.kind = kind
        self.message = message
    }
}

public struct Request: Codable, Equatable {
    public let id: UUID
    public var policy: Policy
    public var endAt: Date?
    public init(id: UUID = UUID(), policy: Policy, endAt: Date? = nil) {
        self.id = id
        self.policy = policy
        self.endAt = endAt
    }
}

public struct Session: Codable, Equatable, Identifiable {
    public static let restorationDelay: TimeInterval = 30
    public let id: UUID
    public let started: Date
    public let startBattery: Int
    public let simulated: Bool
    public private(set) var reading: Reading
    public private(set) var policy: Policy
    public private(set) var endAt: Date?
    public private(set) var ended: Date?
    public private(set) var reason: Stop?
    public private(set) var baseline: Int?
    public private(set) var outageLow: Int?
    public private(set) var completedConsumption = 0
    public private(set) var events: [SessionEvent] = []

    private var closedSeen = false
    private var batteryElapsed: TimeInterval = 0
    private var lastTick: TimeInterval
    private var restorationSince: TimeInterval?
    private var warned = false

    public var cutoff: Int {
        var result = policy.reserve
        if let baseline {
            result = max(result, baseline - policy.budget)
            if policy.cumulativeBudget > 0 {
                result = max(result, baseline - max(0, policy.cumulativeBudget - completedConsumption))
            }
        }
        return result
    }

    public var outageConsumption: Int {
        guard let baseline, let outageLow else { return 0 }
        return max(0, baseline - outageLow)
    }
    public var totalConsumption: Int { completedConsumption + outageConsumption }
    public var remainingBudget: Int? {
        guard baseline != nil, let percent = reading.percent else { return nil }
        return max(0, min(percent, outageLow ?? percent) - cutoff)
    }

    public init(request: Request, reading: Reading, now: Date, tick: TimeInterval, simulated: Bool) throws {
        guard request.policy.valid, request.endAt.map({ $0 > now }) ?? true else { throw Stop.invalid }
        guard let percent = reading.percent, (0...100).contains(percent),
              let power = reading.power, let thermal = reading.thermal,
              !request.policy.endOnOpen || reading.lidClosed != nil else { throw Stop.monitoring }
        guard !thermal.unsafe else { throw Stop.thermal }
        guard percent > request.policy.reserve else { throw Stop.reserve }
        guard !power.drawingBattery || (!request.policy.requiresExternal && request.policy.allowsBattery) else {
            throw Stop.disconnected
        }
        guard !power.drawingBattery || request.policy.budget > 0 else { throw Stop.budget }

        id = request.id
        started = now
        startBattery = percent
        self.simulated = simulated
        self.reading = reading
        policy = request.policy
        endAt = request.endAt
        lastTick = tick
        closedSeen = reading.lidClosed == true
        if power.drawingBattery {
            baseline = percent
            outageLow = percent
        }
        record(now, .started, simulated ? "Simulation started" : "Closed-lid session started")
        if thermal == .fair { record(now, .thermalWarning, "Thermal condition is Fair") }
    }

    public mutating func advance(_ next: Reading, now: Date, tick: TimeInterval) {
        guard reason == nil else { return }
        let previous = reading
        reading = next
        defer { lastTick = tick }
        // Charge time against the source that was in effect over the preceding interval.
        if previous.power?.drawingBattery == true { batteryElapsed += max(0, tick - lastTick) }
        guard let percent = next.percent, (0...100).contains(percent),
              let power = next.power, let thermal = next.thermal,
              !policy.endOnOpen || next.lidClosed != nil else {
            end(.monitoring, at: now)
            return
        }
        if next.thermal != previous.thermal {
            record(now, thermal == .fair ? .thermalWarning : .thermalChanged, "Thermal condition is \(thermal.rawValue)")
        }
        if thermal.unsafe { end(.thermal, at: now); return }
        if previous.power != power { record(now, .powerChanged, power.rawValue) }

        if power.drawingBattery {
            if baseline == nil {
                baseline = percent
                record(now, .powerLost, "Battery draw began at \(percent)%")
            }
            outageLow = min(outageLow ?? percent, percent)
            restorationSince = nil
        } else if baseline != nil {
            if restorationSince == nil { restorationSince = tick }
            // A transient recovery does not forgive any prior low-water mark.
            if tick - (restorationSince ?? tick) >= Self.restorationDelay {
                completedConsumption += outageConsumption
                baseline = nil
                outageLow = nil
                restorationSince = nil
                warned = false
                record(now, .powerRestored, "External power stable for 30 seconds")
            }
        }

        if percent <= policy.reserve { end(.reserve, at: now) }
        else if power.drawingBattery && !policy.allowsBattery { end(.disconnected, at: now) }
        else if baseline != nil && outageConsumption >= policy.budget { end(.budget, at: now) }
        else if policy.cumulativeBudget > 0 && totalConsumption >= policy.cumulativeBudget {
            end(.cumulative, at: now)
        } else if policy.batteryMinutes > 0 && batteryElapsed >= Double(policy.batteryMinutes) * 60 {
            end(.batteryTime, at: now)
        } else if let endAt, endAt <= now { end(.expired, at: now) }
        else if policy.endOnOpen && closedSeen && next.lidClosed == false { end(.lid, at: now) }

        if next.lidClosed == true { closedSeen = true }
        if reason == nil, !warned, let remainingBudget, remainingBudget <= 3 {
            record(now, .budgetWarning, "\(remainingBudget) percentage points to the effective cutoff")
            warned = true
        }
    }

    public mutating func update(_ policy: Policy, endAt: Date?, now: Date, tick: TimeInterval) throws {
        guard reason == nil, policy.valid else { throw Stop.invalid }
        if self.policy != policy || self.endAt != endAt {
            record(now, .settingsChanged, "Session settings updated")
        }
        self.policy = policy
        self.endAt = endAt
        advance(reading, now: now, tick: tick)
    }

    public mutating func end(_ reason: Stop, at date: Date) {
        guard self.reason == nil else { return }
        self.reason = reason
        ended = date
        record(date, .ended, reason.rawValue)
    }

    private mutating func record(_ date: Date, _ kind: EventKind, _ message: String) {
        events.append(SessionEvent(date, kind, message))
        if events.count > 256 { events.remove(at: 1) }
    }
}
