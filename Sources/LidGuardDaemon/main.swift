import Darwin
import Foundation
import LidCore
import LidSystem
import SystemConfiguration

final class Controller {
    let store: RecoveryStore
    private let hardware = Hardware()
    private var observer: HardwareEvents?
    private var session: Session?
    private var owner: UUID?
    private var ownerUID: uid_t?
    private var error: String?

    init(_ store: RecoveryStore) {
        self.store = store
        observer = HardwareEvents { [weak self] in self?.check() }
        do {
            try store.locked {
                if let lease = try store.load() {
                    try store.recover(lease, reason: .recovery, report: true)
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func status(peer: Peer) -> Status {
        let visible = ownerUID == peer.uid ? session : nil
        let pending: Bool
        do { pending = try store.load() != nil && (visible == nil || visible?.reason != nil) }
        catch { pending = true }
        return Status(session: visible, overrideEnabled: try? store.transaction.settings.overrideEnabled(),
                      watchdogReady: store.watchdogReady, pendingRecovery: pending,
                      recovery: store.recovery, error: error)
    }

    func start(_ request: Request, peer: Peer) throws {
        guard peer.isConsoleUser else { throw Stop.permission }
        guard session?.reason != nil || session == nil else { throw Stop.conflict }
        guard observer?.ready == true, store.watchdogReady else { throw Stop.monitoring }
        let now = Date()
        let tick = Hardware.tick
        let next = try Session(request: request, reading: hardware.read(), now: now, tick: tick, simulated: false)
        do {
            try store.locked {
                guard try store.load() == nil, try !store.transaction.settings.overrideEnabled() else { throw Stop.conflict }
                if request.policy.lowPower { _ = try store.transaction.settings.batteryLowPower() }
                var lease = Lease(id: request.id, boot: store.boot, tick: tick)
                try store.save(lease)
                do {
                    try store.transaction.activate()
                } catch Stop.conflict {
                    try store.remove()
                    throw Stop.conflict
                }
                try syncLowPower(next, lease: &lease)
            }
        } catch {
            // The watchdog will recover an incomplete transaction even if this process dies here.
            try? store.locked {
                if let lease = try store.load(), lease.id == request.id {
                    try store.recover(lease, reason: .operation, report: true)
                }
            }
            throw error
        }
        error = nil
        owner = peer.id
        ownerUID = peer.uid
        session = next
    }

    func renew(_ update: Update, peer: Peer) throws {
        guard owner == peer.id, let current = session, current.id == update.id, current.reason == nil else {
            throw Stop.watchdog
        }
        guard peer.isConsoleUser else { finish(.logout); throw Stop.logout }
        try store.locked {
            guard var lease = try store.load(), lease.id == update.id,
                  lease.valid(boot: store.boot, tick: Hardware.tick) else { throw Stop.watchdog }
            var next = current
            let now = Date()
            let tick = Hardware.tick
            let reading = hardware.read()
            // Apply edits with the latest sample, preserving event baselines.
            let original = next.policy
            if original != update.policy || next.endAt != update.endAt {
                try next.update(update.policy, endAt: update.endAt, now: now, tick: tick)
            }
            next.advance(reading, now: now, tick: tick)
            session = next
            if next.reason == nil {
                lease.expires = tick + Lease.duration
                try store.renew(lease)
                try syncLowPower(next, lease: &lease)
            }
        }
        check()
    }

    func stop(_ request: StopRequest, peer: Peer) throws {
        guard [.manual, .emergency, .quit, .logout, .systemSleep, .lock].contains(request.reason)
        else { throw Stop.invalid }
        if owner == peer.id, request.id == session?.id {
            finish(request.reason)
        } else if request.reason == .emergency && peer.isConsoleUser {
            finish(.emergency)
        } else {
            throw Stop.permission
        }
    }

    func disconnected(_ peerID: UUID) {
        if owner == peerID { finish(.quit) }
    }

    func check() {
        guard var current = session, current.reason == nil else {
            if let current = session, let reason = current.reason { finish(reason) }
            return
        }
        let now = Date()
        current.advance(hardware.read(), now: now, tick: Hardware.tick)
        session = current
        if let reason = current.reason { finish(reason); return }
        guard observer?.ready == true, store.watchdogReady else { finish(.monitoring); return }
        do {
            try store.locked {
                guard var lease = try store.load(), lease.id == current.id,
                      lease.valid(boot: store.boot, tick: Hardware.tick) else { throw Stop.watchdog }
                guard try store.transaction.settings.overrideEnabled() else { throw Stop.conflict }
                try syncLowPower(current, lease: &lease)
            }
        } catch RecoveryLock.busy {
            // An independent recovery transaction may be in progress.
            // The existing lease still bounds the session.
        } catch let reason as Stop {
            finish(reason)
        } catch {
            finish(.operation)
        }
    }

    func finish(_ reason: Stop) {
        session?.end(reason, at: Date())
        do {
            try store.locked {
                guard let lease = try store.load(), session?.id == lease.id else { return }
                try store.recover(lease, reason: session?.reason ?? reason, report: false)
            }
            error = nil
        } catch {
            self.error = "Recovery pending: \(error.localizedDescription)"
            store.log.error("Recovery pending: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func syncLowPower(_ session: Session, lease: inout Lease) throws {
        let settings = store.transaction.settings
        if session.policy.lowPower && session.reading.power?.drawingBattery == true {
            if lease.previousLowPower == nil, try settings.batteryLowPower() == 0 {
                lease.previousLowPower = 0
                try store.save(lease)
                try settings.setBatteryLowPower(1)
                guard try settings.batteryLowPower() == 1 else { throw Stop.operation }
            }
        } else if lease.previousLowPower != nil {
            try store.transaction.restoreLowPower(&lease)
            try store.save(lease)
        }
    }
}

final class Peer: NSObject, GuardIPC {
    let id = UUID()
    let uid: uid_t
    private let controller: Controller

    var isConsoleUser: Bool {
        var consoleUID = uid_t.max
        guard SCDynamicStoreCopyConsoleUser(nil, &consoleUID, nil) != nil else { return false }
        return uid == consoleUID && uid >= 501
    }

    init(uid: uid_t, controller: Controller) {
        self.uid = uid
        self.controller = controller
    }

    func inspect(_ reply: @escaping (Data) -> Void) { perform(reply) {} }
    func start(_ data: Data, reply: @escaping (Data) -> Void) {
        perform(reply) { try self.controller.start(self.decode(Request.self, data), peer: self) }
    }
    func heartbeat(_ data: Data, reply: @escaping (Data) -> Void) {
        perform(reply) {
            do { try self.controller.renew(self.decode(Update.self, data), peer: self) }
            catch {
                self.controller.check()
                throw error
            }
        }
    }
    func stop(_ data: Data, reply: @escaping (Data) -> Void) {
        perform(reply) { try self.controller.stop(self.decode(StopRequest.self, data), peer: self) }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard data.count < 8192 else { throw Stop.invalid }
        return try JSONDecoder().decode(type, from: data)
    }

    private func perform(_ reply: @escaping (Data) -> Void, _ work: @escaping () throws -> Void) {
        DispatchQueue.main.async {
            var operationError: String?
            do { try work() } catch { operationError = error.localizedDescription }
            var status = self.controller.status(peer: self)
            if let operationError { status.error = operationError }
            reply((try? JSONEncoder().encode(status)) ?? Data())
        }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    let controller: Controller
    init(_ controller: Controller) { self.controller = controller }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let peer = Peer(uid: connection.effectiveUserIdentifier, controller: controller)
        guard peer.uid >= 501 else { return false }
        connection.exportedInterface = NSXPCInterface(with: GuardIPC.self)
        connection.exportedObject = peer
        let id = peer.id
        connection.invalidationHandler = { [weak controller] in
            DispatchQueue.main.async { controller?.disconnected(id) }
        }
        connection.resume()
        return true
    }
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--probe"] {
        struct Probe: Encodable {
            let reading: Reading
            let overrideEnabled: Bool?
        }
        let snapshot = Probe(reading: Hardware().read(), overrideEnabled: try? SystemSleep().overrideEnabled())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(snapshot), as: UTF8.self))
        exit(0)
    }
    if arguments.count == 2, arguments.first == "--verify-local-pin" {
        guard let requirement = LocalTrust.pinnedRequirement(identifier: Services.binaryID, hash: arguments[1]),
              LocalTrust.matchesSelf(requirement) else { throw Stop.permission }
        exit(0)
    }
    let local = [["--local-helper"], ["--local-watchdog"], ["--local-recover"]].contains(arguments)
    guard local || arguments.isEmpty || arguments == ["--watchdog"] else { throw Stop.invalid }
    let peerRequirement = local ? LocalTrust.peerRequirement(own: Services.binaryID, peer: Services.appID) : nil
    guard !local || peerRequirement != nil else { throw Stop.permission }
    let store = try RecoveryStore()
    if arguments == ["--local-recover"] {
        try store.locked {
            if let lease = try store.load() { try store.recover(lease, reason: .recovery, report: true) }
        }
        exit(0)
    }
    if arguments == ["--watchdog"] || arguments == ["--local-watchdog"] {
        let watchdog = Watchdog(store)
        watchdog.patrol()
        let timer = Timer(timeInterval: 3, repeats: true) { _ in watchdog.patrol() }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.run()
    } else {
        guard let requirement = local ? peerRequirement : Services.requirement(for: Services.appID)
        else { throw Stop.permission }
        let controller = Controller(store)
        let delegate = ListenerDelegate(controller)
        let listener = NSXPCListener(machServiceName: Services.helper)
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = delegate
        listener.resume()
        let timer = Timer(timeInterval: 2, repeats: true) { _ in controller.check() }
        RunLoop.main.add(timer, forMode: .common)
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler { controller.finish(.quit); exit(0) }
        termination.resume()
        withExtendedLifetime((delegate, listener, termination)) { RunLoop.main.run() }
    }
} catch {
    FileHandle.standardError.write(Data("LidGuard daemon: \(error.localizedDescription)\n".utf8))
    exit(1)
}
