import Foundation
import Security
import LidCore

public enum Services {
    public static let appID = "com.lidguard.app"
    public static let helper = "com.lidguard.helper"
    public static let watchdog = "com.lidguard.watchdog"
    public static let binaryID = "com.lidguard.daemon"

    public static func requirement(for identifier: String) -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let team = (information as NSDictionary?)?[kSecCodeInfoTeamIdentifier] as? String,
              team.utf8.count == 10,
              team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
        else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
}

public struct Update: Codable {
    public let id: UUID
    public let policy: Policy
    public let endAt: Date?
    public init(id: UUID, policy: Policy, endAt: Date?) {
        self.id = id
        self.policy = policy
        self.endAt = endAt
    }
}

public struct StopRequest: Codable {
    public let id: UUID?
    public let reason: Stop
    public init(id: UUID?, reason: Stop) { self.id = id; self.reason = reason }
}

public struct Status: Codable {
    public var session: Session?
    public var overrideEnabled: Bool?
    public var watchdogReady: Bool
    public var pendingRecovery: Bool
    public var recovery: String?
    public var error: String?
    public init(session: Session? = nil, overrideEnabled: Bool? = nil, watchdogReady: Bool = false,
                pendingRecovery: Bool = false, recovery: String? = nil, error: String? = nil) {
        self.session = session
        self.overrideEnabled = overrideEnabled
        self.watchdogReady = watchdogReady
        self.pendingRecovery = pendingRecovery
        self.recovery = recovery
        self.error = error
    }
}

@objc public protocol GuardIPC {
    func inspect(_ reply: @escaping (Data) -> Void)
    func start(_ data: Data, reply: @escaping (Data) -> Void)
    func heartbeat(_ data: Data, reply: @escaping (Data) -> Void)
    func stop(_ data: Data, reply: @escaping (Data) -> Void)
}
