import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import LidCore
import LidSystem
import ServiceManagement
import UserNotifications

@MainActor
final class HelperClient {
    private var connection: NSXPCConnection?

    func disconnect() {
        connection?.invalidate()
        connection = nil
    }

    private func connect() throws -> NSXPCConnection {
        if let connection { return connection }
        guard let requirement = Enrollment.localPeerRequirement ?? Services.requirement(for: Services.binaryID)
        else { throw Stop.permission }
        let connection = NSXPCConnection(machServiceName: Services.helper, options: .privileged)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: GuardIPC.self)
        connection.resume()
        self.connection = connection
        return connection
    }

    func send(_ operation: @escaping (GuardIPC, @escaping (Data) -> Void) -> Void) async throws -> Status {
        let connection = try connect()
        do {
            return try await withCheckedThrowingContinuation { continuation in
                let reply = Reply(continuation)
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { reply.complete(.failure(Stop.watchdog)) }
                guard let proxy = connection.remoteObjectProxyWithErrorHandler({
                    reply.complete(.failure($0))
                }) as? GuardIPC else { reply.complete(.failure(Stop.permission)); return }
                operation(proxy) { data in
                    reply.complete(Result { try JSONDecoder().decode(Status.self, from: data) })
                }
            }
        } catch {
            disconnect()
            throw error
        }
    }

    private final class Reply: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Status, any Error>?
        init(_ continuation: CheckedContinuation<Status, any Error>) { self.continuation = continuation }
        func complete(_ result: Result<Status, any Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }
    }
}

enum Enrollment {
    static let helper = SMAppService.daemon(plistName: Services.helper + ".plist")
    static let watchdog = SMAppService.daemon(plistName: Services.watchdog + ".plist")
    static var localPeerRequirement: String? {
        guard Bundle.main.bundleURL.path == "/Applications/LidGuard.app" else { return nil }
        return LocalTrust.peerRequirement(own: Services.appID, peer: Services.binaryID)
    }
    static var local: Bool { localPeerRequirement != nil }
    static var enabled: Bool { local || (helper.status == .enabled && watchdog.status == .enabled) }
    static var canInstall: Bool {
        guard Bundle.main.bundleURL.path == "/Applications/LidGuard.app",
              !LocalTrust.installed, Services.requirement(for: Services.appID) != nil else { return false }
        let fm = FileManager.default
        let paths = ["", "/Contents", "/Contents/MacOS", "/Contents/Library", "/Contents/Library/LaunchDaemons",
                     "/Contents/MacOS/LidGuardDaemon", "/Contents/Library/LaunchDaemons/\(Services.helper).plist",
                     "/Contents/Library/LaunchDaemons/\(Services.watchdog).plist"]
        return paths.allSatisfy {
            guard let attrs = try? fm.attributesOfItem(atPath: Bundle.main.bundleURL.path + $0),
                  let owner = attrs[.ownerAccountID] as? NSNumber,
                  let permissions = attrs[.posixPermissions] as? NSNumber else { return false }
            return owner.intValue == 0 && permissions.intValue & 0o022 == 0
                && (attrs[.type] as? FileAttributeType) != .typeSymbolicLink
        }
    }
    static func install() throws {
        guard canInstall else { throw Stop.permission }
        for service in [watchdog, helper] where service.status == .notRegistered { try service.register() }
    }
    static func uninstall() throws {
        for service in [helper, watchdog] where service.status != .notRegistered && service.status != .notFound {
            try service.unregister()
        }
    }
}

enum ScreenLock {
    static var verified: Bool {
        guard let state = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return state["CGSSessionScreenIsLocked"] as? Bool == true
    }

    @MainActor static func lock() async throws {
        if verified { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options),
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: false)
        else { throw Stop.lock }
        for event in [down, up] {
            event.flags = [.maskControl, .maskCommand]
            event.post(tap: .cghidEventTap)
        }
        let deadline = Hardware.tick + 4
        while Hardware.tick < deadline {
            if verified { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Stop.lock
    }
}

final class Shortcut {
    static let keys: [String: UInt32] = [
        "K": UInt32(kVK_ANSI_K), "L": UInt32(kVK_ANSI_L), "U": UInt32(kVK_ANSI_U),
        "F8": UInt32(kVK_F8), "F9": UInt32(kVK_F9), "F10": UInt32(kVK_F10)
    ]
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            guard let data else { return OSStatus(eventNotHandledErr) }
            Unmanaged<Shortcut>.fromOpaque(data).takeUnretainedValue().action()
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func configure(_ key: String) -> Bool {
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        if key.isEmpty { return true }
        guard let code = Self.keys[key], handler != nil else { return false }
        let id = EventHotKeyID(signature: 0x4C494447, id: 1)
        return RegisterEventHotKey(code, UInt32(cmdKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

enum Alerts {
    static func authorize() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func send(_ event: SessionEvent) {
        let content = UNMutableNotificationContent()
        content.title = "LidGuard"
        content.body = event.message
        content.sound = .default
        let request = UNNotificationRequest(identifier: event.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
