import Foundation
import LidCore
import LidSystem
import Testing

private let epoch = Date(timeIntervalSince1970: 10_000)

private struct Harness {
    var session: Session
    var tick: TimeInterval = 0

    init(_ percent: Int = 90, power: Power = .external, policy: Policy = Policy(), end: TimeInterval? = nil) throws {
        session = try Session(request: Request(policy: policy, endAt: end.map { epoch.addingTimeInterval($0) }),
                              reading: Reading(percent, power, .nominal, false), now: epoch, tick: 0, simulated: true)
    }

    mutating func sample(_ percent: Int?, _ power: Power?, thermal: Thermal? = .nominal,
                         lid: Bool? = false, after: TimeInterval = 1) {
        tick += after
        session.advance(Reading(percent, power, thermal, lid), now: epoch.addingTimeInterval(tick), tick: tick)
    }

    mutating func edit(_ policy: Policy) throws {
        try session.update(policy, endAt: session.endAt, now: epoch.addingTimeInterval(tick), tick: tick)
    }
}

@Test(arguments: [(70, 10, 60), (85, 10, 75), (100, 5, 95), (35, 10, 30)])
func exactOutageBaseline(example: (Int, Int, Int)) throws {
    let (baseline, budget, cutoff) = example
    var policy = Policy()
    policy.budget = budget
    var h = try Harness(91, policy: policy)
    h.sample(baseline, .external)
    h.sample(baseline, .battery)
    #expect(h.session.baseline == baseline)
    #expect(h.session.cutoff == cutoff)
    h.sample(cutoff + 1, .battery)
    #expect(h.session.remainingBudget == 1)
    #expect(h.session.reason == nil)
    h.sample(cutoff, .battery)
    #expect(h.session.reason == (cutoff == 30 ? Stop.reserve : Stop.budget))
}

@Test func reserveOnExternalPowerAndAtStart() throws {
    #expect(throws: Stop.reserve) { try Harness(30) }
    var h = try Harness(31)
    h.sample(30, .external)
    #expect(h.session.reason == .reserve)
}

@Test func zeroBudgetAndPluggedInMode() throws {
    var policy = Policy()
    policy.budget = 0
    var h = try Harness(policy: policy)
    h.sample(80, .battery)
    #expect(h.session.reason == .budget)
    policy.mode = .pluggedIn
    var plugged = try Harness(policy: policy)
    plugged.sample(80, .battery)
    #expect(plugged.session.reason == .disconnected)
}

@Test func rapidOutagesKeepTheOriginalBaseline() throws {
    var h = try Harness()
    h.sample(70, .battery)
    h.sample(66, .battery)
    h.sample(66, .external)
    h.sample(66, .battery, after: 29)
    h.sample(65, .external)
    h.sample(65, .battery, after: 4)
    #expect(h.session.baseline == 70)
    h.sample(60, .battery)
    #expect(h.session.reason == .budget)
}

@Test func stableRestorationAndCumulativeBudget() throws {
    var policy = Policy()
    policy.cumulativeBudget = 12
    var h = try Harness(policy: policy)
    h.sample(75, .battery)
    h.sample(68, .battery)
    h.sample(75, .external)
    h.sample(76, .external, after: Session.restorationDelay)
    #expect(h.session.baseline == nil)
    #expect(h.session.totalConsumption == 7)
    h.sample(76, .battery)
    #expect(h.session.baseline == 76)
    #expect(h.session.cutoff == 71)
    h.sample(71, .battery)
    #expect(h.session.reason == .cumulative)
}

@Test func insufficientPowerAndDirectBatteryStart() throws {
    #expect(throws: Stop.disconnected) { try Harness(80, power: .battery) }
    #expect(throws: Stop.disconnected) { try Harness(80, power: .insufficient) }
    var policy = Policy()
    policy.mode = .battery
    var h = try Harness(80, power: .battery, policy: policy)
    #expect(h.session.baseline == 80)
    h.sample(77, .insufficient)
    #expect(h.session.baseline == 80)
    h.sample(70, .insufficient)
    #expect(h.session.reason == .budget)

    var plugged = try Harness()
    plugged.sample(85, .insufficient)
    #expect(plugged.session.baseline == 85)
    #expect(plugged.session.cutoff == 75)
}

@Test func editedSafetyLimitsApplyToTheSameOutage() throws {
    var h = try Harness()
    h.sample(80, .battery)
    h.sample(74, .battery)
    var policy = Policy()
    policy.budget = 5
    try h.edit(policy)
    #expect(h.session.baseline == 80)
    #expect(h.session.reason == .budget)
}

@Test func thermalStatesRequireNewSessionAfterShutdown() throws {
    var h = try Harness()
    h.sample(90, .external, thermal: .fair)
    #expect(h.session.reason == nil)
    #expect(h.session.events.contains { $0.kind == .thermalWarning })
    h.sample(90, .external, thermal: .serious)
    #expect(h.session.reason == .thermal)
    h.sample(90, .external)
    #expect(h.session.reason == .thermal)

    var critical = try Harness()
    critical.sample(90, .external, thermal: .critical)
    #expect(critical.session.reason == .thermal)
}

@Test func expirationBatteryTimerAndManualCancellation() throws {
    var h = try Harness(end: 60)
    h.sample(90, .external, after: 59)
    #expect(h.session.reason == nil)
    h.sample(90, .external)
    #expect(h.session.reason == .expired)
    h.session.end(.manual, at: epoch)
    #expect(h.session.reason == .expired)

    var policy = Policy()
    policy.batteryMinutes = 1
    var battery = try Harness(policy: policy)
    battery.sample(90, .battery)
    battery.sample(90, .external, after: 35)
    battery.sample(90, .battery, after: 10)
    battery.sample(90, .battery, after: 25)
    #expect(battery.session.reason == .batteryTime)

    var manual = try Harness()
    manual.session.end(.emergency, at: epoch)
    #expect(manual.session.reason == .emergency)
}

@Test func essentialMonitoringAndLidEvents() throws {
    for sample in [Reading(nil, .external, .nominal), Reading(80, nil, .nominal), Reading(80, .external, nil)] {
        var h = try Harness()
        h.sample(sample.percent, sample.power, thermal: sample.thermal)
        #expect(h.session.reason == .monitoring)
    }
    var policy = Policy()
    policy.endOnOpen = true
    var h = try Harness(policy: policy)
    h.sample(90, .external, lid: false)
    #expect(h.session.reason == nil)
    h.sample(90, .external, lid: true)
    h.sample(90, .external, lid: false)
    #expect(h.session.reason == .lid)
}

private final class MockSleep: SleepSettings {
    var enabled = false
    var lowPower = 0
    var denied = false
    var ignoreWrite = false
    var writes = 0
    var sleepRequests = 0

    func overrideEnabled() throws -> Bool { enabled }
    func setOverride(_ enabled: Bool) throws {
        if denied { throw Stop.permission }
        writes += 1
        if !ignoreWrite { self.enabled = enabled }
    }
    func batteryLowPower() throws -> Int { lowPower }
    func setBatteryLowPower(_ value: Int) throws { lowPower = value }
    func requestSleep() throws { sleepRequests += 1 }
}

@Test func conflictDenialAndFailedReadback() throws {
    let sleep = MockSleep()
    let transaction = SleepTransaction(sleep)
    sleep.enabled = true
    #expect(throws: Stop.conflict) { try transaction.activate() }
    #expect(sleep.writes == 0)
    sleep.enabled = false
    sleep.denied = true
    #expect(throws: Stop.permission) { try transaction.activate() }
    sleep.denied = false
    sleep.ignoreWrite = true
    #expect(throws: Stop.operation) { try transaction.activate() }
}

@Test func leaseExpiryAndBootMismatchRecoverPriorSettings() throws {
    var lease = Lease(id: UUID(), boot: "boot-A", tick: 10)
    lease.previousLowPower = 0
    let sleep = MockSleep()
    let transaction = SleepTransaction(sleep)
    try transaction.activate()
    sleep.lowPower = 1
    #expect(lease.valid(boot: "boot-A", tick: 25.99))
    #expect(!lease.valid(boot: "boot-A", tick: 26))
    let durable = try JSONEncoder().encode(lease)
    var recovered = try JSONDecoder().decode(Lease.self, from: durable)
    #expect(!recovered.valid(boot: "boot-B", tick: 0))
    try transaction.restore(&recovered)
    #expect(!sleep.enabled)
    #expect(sleep.lowPower == 0)
    #expect(recovered.previousLowPower == nil)
    try transaction.restore(&recovered)
    #expect(sleep.writes == 2)
}

@Test func failedRecoveryCanRetryAndPreservesExternalChange() throws {
    let sleep = MockSleep()
    let transaction = SleepTransaction(sleep)
    var lease = Lease(id: UUID(), boot: "boot", tick: 0)
    lease.previousLowPower = 0
    sleep.enabled = true
    sleep.ignoreWrite = true
    #expect(throws: Stop.operation) { try transaction.restore(&lease) }
    #expect(lease.previousLowPower == 0)
    sleep.ignoreWrite = false
    sleep.lowPower = 0
    try transaction.restore(&lease)
    #expect(!sleep.enabled)
    #expect(sleep.lowPower == 0)
    #expect(lease.previousLowPower == nil)
}

@Test func onlyTheBatteryProfileIsUsedForLowPower() {
    #expect(SystemSleep.batteryLowPower(in: "Battery Power:\n lowpowermode 0\nAC Power:\n lowpowermode 1") == 0)
    #expect(SystemSleep.batteryLowPower(in: "AC Power:\n lowpowermode 1") == nil)
    #expect(SystemSleep.batteryLowPower(in: "Battery Power:\n lowpowermode 2") == nil)
}

@Test func thermalRecoveryRequestsSleepEvenIfRestorationFails() {
    let sleep = MockSleep()
    let transaction = SleepTransaction(sleep)
    var lease = Lease(id: UUID(), boot: "boot", tick: 0)
    sleep.enabled = true
    sleep.denied = true
    #expect(throws: Stop.permission) { try transaction.restore(&lease, requestSleep: true) }
    #expect(sleep.sleepRequests == 1)
}
