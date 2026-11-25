import Darwin
import Foundation
import Security

public enum LocalTrust {
    public static let directory = "/Library/PrivilegedHelperTools/com.lidguard.local"

    private struct Pins: Decodable {
        let app: String
        let daemon: String
    }

    public static var installed: Bool { readPins() != nil }

    public static func peerRequirement(own: String, peer: String) -> String? {
        guard let pins = readPins(),
              let ownRequirement = requirement(own, pins),
              matchesSelf(ownRequirement) else { return nil }
        return requirement(peer, pins)
    }

    public static func pinnedRequirement(identifier: String, hash: String) -> String? {
        guard [Services.appID, Services.binaryID].contains(identifier), hash.utf8.count == 40,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return "identifier \"\(identifier)\" and cdhash H\"\(hash)\""
    }

    public static func matchesSelf(_ requirement: String) -> Bool {
        var code: SecCode?
        var rule: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess,
              let rule else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }

    private static func requirement(_ id: String, _ pins: Pins) -> String? {
        pinnedRequirement(identifier: id, hash: id == Services.appID ? pins.app : pins.daemon)
    }

    private static func readPins() -> Pins? {
        for dir in ["/Library", "/Library/PrivilegedHelperTools", directory] {
            var info = stat()
            guard lstat(dir, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o022 == 0 else { return nil }
        }
        let fd = open(directory + "/trust.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o022 == 0, (1...512).contains(info.st_size),
              let data = try? FileHandle(fileDescriptor: fd).read(upToCount: 512),
              let pins = try? JSONDecoder().decode(Pins.self, from: data),
              requirement(Services.appID, pins) != nil, requirement(Services.binaryID, pins) != nil else { return nil }
        return pins
    }
}
