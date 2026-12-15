//
//  SettingsProcessParentAuth.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Darwin
import Foundation
import os.lock
import OSLog
import Security
import ThawModuleKit

/// Defense-in-depth parent authentication for `Thaw --settings`.
///
/// Layer 2 (confined filenames and descriptor checks at use) is the primary security boundary.
/// This check rejects casual direct launches from shells, scripts, or unrelated processes before
/// TipKit or SwiftUI starts in Settings mode; refusal exits with `EX_NOPERM` (77) so the host
/// opens Settings in-app instead.
nonisolated enum SettingsProcessParentAuth {
    /// Reason a Settings child refused its parent process.
    enum Reason: String, Equatable, Sendable {
        case parentIsLaunchdOrInvalid
        case parentChangedDuringCheck
        case stdinNotPipe
        case parentProcessUnavailable
        case parentDifferentUID
        case ownSignatureUnverified
        case ownIdentityUnavailable
        case parentSignatureRefused
        case parentExecutableMismatch
        case codeHashMismatchOrMissing

        /// The reason's fixed name, safe for public logs.
        var logToken: String { rawValue }
    }

    enum Decision: Equatable, Sendable {
        case allow(pid_t)
        case refuse(Reason)
    }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab",
        category: "SettingsProcessParentAuth"
    )

    /// `kSecCodeSignatureLinkerSigned` (`0x20000`): linker-generated ad-hoc signature in
    /// `CODE_SIGNING_ALLOWED=NO` builds (`Rebrab Test.app`) where Xcode skips bundle resource sealing.
    static let linkerSignedFlag: UInt32 = 0x0002_0000

    private static let hostPIDLock = OSAllocatedUnfairLock<pid_t?>(initialState: nil)

    /// Authenticated host PID when running as the Settings child, or nil outside Settings mode.
    static var authenticatedHostPID: pid_t? {
        get { hostPIDLock.withLock { $0 } }
        set { hostPIDLock.withLock { $0 = newValue } }
    }

    /// Yields activation to the authenticated host app when running as the Settings child.
    @MainActor
    static func yieldActivationToHost() {
        guard let hostPID = authenticatedHostPID,
              let app = NSRunningApplication(processIdentifier: hostPID)
        else { return }
        NSApp.yieldActivation(to: app)
    }

    /// Verifies that the live parent process is this app's own running instance over a pipe.
    static func verifyLiveParent() -> pid_t? {
        let ppidBefore = getppid()
        let decision = verifyLiveProcess(
            candidatePID: ppidBefore,
            afterInspectionPID: { getppid() },
            stdinIsFIFO: isStdinPipe()
        )
        switch decision {
        case let .allow(pid):
            return pid
        case let .refuse(reason):
            logger.error("Refusing Settings child launch: \(reason.logToken, privacy: .public)")
            return nil
        }
    }

    /// Live identity check against `candidatePID`; hosted tests call this with the current PID.
    static func verifyLiveProcess(
        candidatePID: pid_t,
        afterInspectionPID: () -> pid_t,
        stdinIsFIFO: Bool
    ) -> Decision {
        let ownSigning = liveOwnSigning()
        let ownBundleURL = Bundle.main.bundleURL
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownExecutableURL = Bundle.main.executableURL
        let ownUID = getuid()
        let parentUID = liveUID(forPID: candidatePID)
        let ownCodeHash: Data? = ownSigning == .noTeam ? liveOwnCodeHash() : nil

        return decide(
            ppidBefore: candidatePID,
            ppidAfter: afterInspectionPID(),
            stdinIsFIFO: stdinIsFIFO,
            ownUID: ownUID,
            parentUID: parentUID,
            ownSigning: ownSigning,
            ownBundleID: ownBundleID,
            ownExecutableURL: ownExecutableURL,
            ownCodeHash: ownCodeHash,
            parentAnchoredCheck: {
                AnchoredTeam.ofProcess(candidatePID, bundleURL: ownBundleURL, bundleIdentifier: ownBundleID)
            },
            parentExecutableURL: { liveExecutableURL(forPID: candidatePID) },
            parentCodeHash: { liveValidatedCodeHash(forPID: candidatePID) }
        )
    }

    /// Pure authentication decision over already-gathered inputs.
    /// `ppidAfter` is evaluated after parent identity checks so PID-reuse races are bracketed.
    static func decide(
        ppidBefore: pid_t,
        ppidAfter: @autoclosure () -> pid_t,
        stdinIsFIFO: Bool,
        ownUID: uid_t,
        parentUID: uid_t?,
        ownSigning: AnchoredTeam.OwnSigning,
        ownBundleID: String?,
        ownExecutableURL: URL?,
        ownCodeHash: Data?,
        parentAnchoredCheck: () -> AnchoredTeam.Check,
        parentExecutableURL: () -> URL?,
        parentCodeHash: () -> Data?,
        samePlace: (URL, URL) -> Bool = ModuleHostAddress.samePlace
    ) -> Decision {
        guard ppidBefore > 1 else { return .refuse(.parentIsLaunchdOrInvalid) }
        guard stdinIsFIFO else { return .refuse(.stdinNotPipe) }
        guard let parentUID else { return .refuse(.parentProcessUnavailable) }
        guard parentUID == ownUID else { return .refuse(.parentDifferentUID) }

        if let refusal = verifySigningIdentity(
            ownSigning: ownSigning,
            ownBundleID: ownBundleID,
            ownExecutableURL: ownExecutableURL,
            ownCodeHash: ownCodeHash,
            parentAnchoredCheck: parentAnchoredCheck,
            parentExecutableURL: parentExecutableURL,
            parentCodeHash: parentCodeHash,
            samePlace: samePlace
        ) {
            return .refuse(refusal)
        }

        guard ppidAfter() == ppidBefore else { return .refuse(.parentChangedDuringCheck) }
        return .allow(ppidBefore)
    }

    private static func verifySigningIdentity(
        ownSigning: AnchoredTeam.OwnSigning,
        ownBundleID: String?,
        ownExecutableURL: URL?,
        ownCodeHash: Data?,
        parentAnchoredCheck: () -> AnchoredTeam.Check,
        parentExecutableURL: () -> URL?,
        parentCodeHash: () -> Data?,
        samePlace: (URL, URL) -> Bool
    ) -> Reason? {
        switch ownSigning {
        case let .team(ownTeam):
            guard ownBundleID != nil else { return .ownIdentityUnavailable }
            guard case let .anchored(parentTeam) = parentAnchoredCheck(), parentTeam == ownTeam else {
                return .parentSignatureRefused
            }
            return nil
        case .noTeam:
            guard let ownExecutableURL,
                  let parentExecutable = parentExecutableURL(),
                  samePlace(parentExecutable, ownExecutableURL)
            else {
                return .parentExecutableMismatch
            }
            guard let ownCodeHash, !ownCodeHash.isEmpty,
                  let parentHash = parentCodeHash(), !parentHash.isEmpty,
                  ownCodeHash == parentHash
            else {
                return .codeHashMismatchOrMissing
            }
            return nil
        case .unverified:
            return .ownSignatureUnverified
        }
    }

    /// Pure classification for linker-signed `CODE_SIGNING_ALLOWED=NO` builds where bundle resources are unsealed.
    /// Never permits `codeOnlyValid` when any team identifier is present.
    static func classifyLinkerSignedFallback(
        teamIdentifier: String?,
        flags: UInt32,
        codeOnlyValid: Bool
    ) -> AnchoredTeam.OwnSigning {
        guard teamIdentifier == nil,
              (flags & linkerSignedFlag) != 0,
              codeOnlyValid
        else { return .unverified }
        return .noTeam
    }

    // MARK: - Live Process Inspection

    static func liveOwnSigning() -> AnchoredTeam.OwnSigning {
        let anchored = AnchoredTeam.ofThisProcess()
        if anchored != .unverified {
            return anchored
        }
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              let info = signingInformation(of: code)
        else { return .unverified }
        return classifyLinkerSignedFallback(
            teamIdentifier: AnchoredTeam.teamIdentifier(inSigningInformation: info),
            flags: signatureFlags(in: info),
            codeOnlyValid: SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil) == errSecSuccess
        )
    }

    static func liveOwnCodeHash() -> Data? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return validatedCodeHash(of: code)
    }

    static func liveValidatedCodeHash(forPID pid: pid_t) -> Data? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else {
            return nil
        }
        return validatedCodeHash(of: code)
    }

    private static func validatedCodeHash(of code: SecCode) -> Data? {
        guard let info = signingInformation(of: code) else { return nil }
        let defaultValid = SecCodeCheckValidity(code, [], nil) == errSecSuccess
        if !defaultValid {
            let fallback = classifyLinkerSignedFallback(
                teamIdentifier: AnchoredTeam.teamIdentifier(inSigningInformation: info),
                flags: signatureFlags(in: info),
                codeOnlyValid: SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil) == errSecSuccess
            )
            guard fallback == .noTeam else { return nil }
        }
        guard let hash = info[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty else { return nil }
        return hash
    }

    private static func signingInformation(of code: SecCode) -> [String: Any]? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else {
            return nil
        }
        return info as? [String: Any]
    }

    private static func signatureFlags(in info: [String: Any]) -> UInt32 {
        if let value = info[kSecCodeInfoFlags as String] as? UInt32 { return value }
        if let number = info[kSecCodeInfoFlags as String] as? NSNumber { return number.uint32Value }
        return 0
    }

    private static func isStdinPipe() -> Bool {
        var st = stat()
        guard fstat(STDIN_FILENO, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFIFO
    }

    private static func liveUID(forPID pid: pid_t) -> uid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let copied = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard copied == size else { return nil }
        return info.pbi_uid
    }

    private static func liveExecutableURL(forPID pid: pid_t) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        guard let path = String(bytes: bytes, encoding: .utf8), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }
}
