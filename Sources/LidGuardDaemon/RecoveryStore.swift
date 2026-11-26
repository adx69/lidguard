import Darwin
import Foundation
import LidCore
import LidSystem
import OSLog

enum RecoveryLock: Error {
    case busy
}

struct RecoveryStore {
    private let directory = URL(fileURLWithPath: "/private/var/db/com.lidguard", isDirectory: true)
    private var record: URL { directory.appendingPathComponent("lease.json") }
    private var renewal: URL { directory.appendingPathComponent("renewal") }
    private var pulse: URL { directory.appendingPathComponent("watchdog") }
    private var outcome: URL { directory.appendingPathComponent("recovery.txt") }
    let boot: String
    let transaction = SleepTransaction(SystemSleep())
    let log = Logger(subsystem: "com.lidguard", category: "recovery")

    init() throws {
        guard geteuid() == 0 else { throw Stop.permission }
        var count = 128
        var buffer = [CChar](repeating: 0, count: count)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &count, nil, 0) == 0,
              let bootID = UUID(uuidString: String(cString: buffer)) else { throw Stop.monitoring }
        boot = bootID.uuidString

        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw Stop.operation }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else { throw Stop.permission }
    }

    func locked<T>(_ body: () throws -> T) throws -> T {
        let fd = open(directory.appendingPathComponent("lock").path, O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_RDWR, 0o600)
        guard fd >= 0 else { throw Stop.operation }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno == EWOULDBLOCK { throw RecoveryLock.busy }
            throw Stop.operation
        }
        return try body()
    }

    func load() throws -> Lease? {
        let data: Data
        do { data = try Data(contentsOf: record) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
        var lease = try JSONDecoder().decode(Lease.self, from: data)
        guard !lease.previousOverride, lease.expires.isFinite,
              lease.previousLowPower.map({ $0 == 0 }) ?? true else { throw Stop.operation }
        if let bytes = try? String(contentsOf: renewal, encoding: .utf8) {
            let fields = bytes.split(separator: " ")
            if fields.count == 3, fields[0] == lease.id.uuidString, fields[1] == lease.boot,
               let expires = Double(fields[2]), expires.isFinite, expires > lease.expires {
                lease.expires = expires
            }
        }
        return lease
    }

    func save(_ lease: Lease) throws {
        try JSONEncoder().encode(lease).write(to: record, options: .atomic)
        try flush(record)
    }

    func renew(_ lease: Lease) throws {
        let contents = "\(lease.id.uuidString) \(lease.boot) \(lease.expires)"
        try Data(contents.utf8).write(to: renewal, options: .atomic)
    }

    func remove() throws {
        if unlink(record.path) != 0 && errno != ENOENT { throw Stop.operation }
        _ = unlink(renewal.path)
        try flush(directory)
    }

    private func flush(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Stop.operation }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw Stop.operation }
        if url != directory { try flush(directory) }
    }

    func publishWatchdog() throws {
        try Data("\(boot) \(Hardware.tick)".utf8).write(to: pulse, options: .atomic)
    }

    var watchdogReady: Bool {
        guard let value = try? String(contentsOf: pulse, encoding: .utf8) else { return false }
        let parts = value.split(separator: " ")
        guard parts.count == 2, parts[0] == boot, let tick = Double(parts[1]) else { return false }
        let elapsed = Hardware.tick - tick
        return elapsed >= 0 && elapsed < 8
    }

    var recovery: String? { try? String(contentsOf: outcome, encoding: .utf8) }

    func recover(_ lease: Lease, reason: Stop, report: Bool) throws {
        var lease = lease
        if lease.ending == nil {
            lease.ending = reason
            do { try save(lease) }
            catch {
                log.error("Could not record termination intent; attempting restoration: \(error.localizedDescription, privacy: .public)")
            }
        }
        // Retain shutdown intent for same-boot retries, while restoring settings across any boot.
        try transaction.restore(&lease, requestSleep: lease.ending == .thermal && lease.boot == boot)
        try remove()
        if report {
            let message = "\(Date().formatted(date: .abbreviated, time: .standard)) · \(reason.rawValue)"
            try? Data(message.utf8).write(to: outcome, options: .atomic)
            log.notice("\(reason.rawValue, privacy: .public): restored owned settings")
        }
    }

    func watchdogTick() throws {
        // A pulse means the watchdog also had access to the recovery transaction lock.
        try locked {
            if let lease = try load(), !lease.valid(boot: boot, tick: Hardware.tick) {
                try recover(lease, reason: lease.ending ?? .watchdog, report: true)
            }
            try publishWatchdog()
        }
    }
}

final class Watchdog {
    private let store: RecoveryStore
    private var blockedSince: TimeInterval?
    private var lastIntervention: TimeInterval = -.infinity

    init(_ store: RecoveryStore) { self.store = store }

    func patrol() {
        do {
            try store.watchdogTick()
            blockedSince = nil
        } catch RecoveryLock.busy {
            let now = Hardware.tick
            let since = blockedSince ?? now
            blockedSince = since
            // Only the helper can hold the lock while this process is outside it.
            // Wait through a full lease before asking launchd to release a stalled holder.
            guard now - since >= Lease.duration,
                  now - lastIntervention >= Lease.duration,
                  let lease = try? store.load(),
                  !lease.valid(boot: store.boot, tick: now) else { return }
            lastIntervention = now
            do {
                try SystemSleep.stopStalledHelper()
                store.log.notice("Watchdog intervened in a stalled helper transaction")
            } catch {
                store.log.error("Could not release stalled helper: \(error.localizedDescription, privacy: .public)")
            }
        } catch {
            blockedSince = nil
            store.log.error("Watchdog retry: \(error.localizedDescription, privacy: .public)")
        }
    }
}
