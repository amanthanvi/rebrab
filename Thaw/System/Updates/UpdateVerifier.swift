//
//  UpdateVerifier.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Security
import ThawConcurrency

/// Verify the two identities signed by scripts/release/distribute.py. Neither a GitHub digest
/// nor a signature by a different Developer ID is sufficient to pass these checks.
nonisolated enum UpdateVerifier {
    static let appID = "com.amanthanvi.rebrab"

    @concurrent
    static func verify(_ disk: URL, release: UpdateRelease) async throws {
        do {
            try Task.checkCancellation()
            try verifySignature(disk, isDisk: true)
            try await assess(["--type", "open", "--context", "context:primary-signature", disk.path])
            try await UpdateMount.system.inspect(disk) { mount in
                let app = try payload(at: mount)
                try verifySignature(app, isDisk: false)
                try checkBundle(app, version: release.version, digest: release.digest)
                try await assess(["--type", "execute", app.path])
            }
        } catch {
            throw error as? UpdateFailure ?? UpdateFailure.verification
        }
    }

    static func verifySignature(_ url: URL, isDisk: Bool) throws {
        let identifier = isDisk ? appID + ".dmg" : appID
        let condition = """
        identifier "\(identifier)" and anchor apple generic and notarized
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        and certificate leaf[subject.OU] = "3SW53F7NYJ"
        """
        var requirement: SecRequirement?
        var code: SecStaticCode?
        let flags = kSecCSStrictValidate | kSecCSCheckAllArchitectures | (isDisk ? 0 : kSecCSCheckNestedCode)
        guard SecRequirementCreateWithString(condition as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: flags), requirement) == errSecSuccess
        else { throw UpdateFailure.verification }
    }

    private static func assess(_ arguments: [String]) async throws {
        try Task.checkCancellation()
        try await Task<Void, any Error>.withTimeout(.seconds(60)) {
            try await MaintenanceTools.run(path: "/usr/sbin/spctl", arguments: ["--assess"] + arguments)
        }
    }

    static func payload(at mount: URL) throws -> URL {
        let manager = FileManager.default
        let contents = try Set(manager.contentsOfDirectory(atPath: mount.path))
        let app = mount.appending(path: "Rebrab.app")
        let link = mount.appending(path: "Applications")
        guard contents.subtracting([".fseventsd", ".Trashes", ".Spotlight-V100"]) == ["Rebrab.app", "Applications"],
              try manager.destinationOfSymbolicLink(atPath: link.path) == "/Applications",
              try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
        else { throw UpdateFailure.verification }
        return app
    }

    /// Only the two original, byte-for-byte releases predate the repository rename.
    /// This bundle field never supplies an address to the network client.
    static func acceptsRepository(_ value: String?, version: String, digest: String) -> Bool {
        let repository = "https://github.com/amanthanvi/rebrab"
        if value == repository { return true }
        guard value == repository + "-macos" else { return false }
        switch version {
        case "1.0.0": return digest == "017b6e9ba45ab5246952c8812daf6e9885d2aace3fd75f0bb5b8444a2c555ca1"
        case "1.1.0": return digest == "7ad033a628863871ba63369b21e8c8b7c4e3ec809b21904b035d260fa845f7aa"
        default: return false
        }
    }

    static func checkBundle(_ app: URL, version: String, digest: String) throws {
        let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == appID,
              info["CFBundleExecutable"] as? String == "Rebrab",
              info["CFBundlePackageType"] as? String == "APPL",
              info["LSUIElement"] as? Bool == true,
              info["RebrabAppGroup"] as? String == "3SW53F7NYJ." + appID,
              acceptsRepository(info["ThawRepositoryURL"] as? String, version: version, digest: digest),
              info["CFBundleShortVersionString"] as? String == version,
              let minimum = info["LSMinimumSystemVersion"] as? String,
              let match = minimum.wholeMatch(of: /([0-9]+)\.([0-9]+)(?:\.([0-9]+))?/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3 ?? "0"),
              ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: major, minorVersion: minor, patchVersion: patch))
        else { throw UpdateFailure.verification }
    }
}

/// Own a single private read-only mount until its inspection finishes. Cancelling the
/// caller can discard the update, but must never interrupt the detach.
nonisolated struct UpdateMount: Sendable {
    static let system = UpdateMount { arguments in
        try await Task<Void, any Error>.withTimeout(.seconds(60)) {
            try await MaintenanceTools.run(path: "/usr/bin/hdiutil", arguments: arguments)
        }
    }

    let run: @Sendable ([String]) async throws -> Void

    func inspect(_ disk: URL, body: @escaping @Sendable (URL) async throws -> Void) async throws {
        try Task.checkCancellation()
        let mount = FileManager.default.temporaryDirectory.appending(path: "Rebrab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // rmdir cannot descend into a volume after a failed detach.
        defer { rmdir(mount.path) }
        // Let an in-flight attach settle even after cancellation, so its result tells
        // us whether we own a volume. The inspection itself can stop immediately.
        do {
            try await Task.detached(priority: .utility) {
                try await run(["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, disk.path])
            }.value
        } catch {
            // A timeout can interrupt hdiutil just after the system mounted the volume.
            if (try? mount.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true {
                try await detach(mount)
            }
            throw error
        }
        do {
            try Task.checkCancellation()
            try await body(mount)
        } catch {
            try await detach(mount)
            throw error
        }
        try await detach(mount)
        try Task.checkCancellation()
    }

    private func detach(_ mount: URL) async throws {
        do {
            try await Task.detached(priority: .utility) {
                try await run(["detach", mount.path])
            }.value
        } catch {
            throw UpdateFailure.detach
        }
    }
}
