//
//  SettingsURISender.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Algorithms
import AppKit
import Security
import ThawModuleKit

/// The app that sent a rebrab:// Apple Event, identified by its own validated code signature
/// so another app can't borrow a grant by claiming the same bundle ID.
nonisolated struct SettingsURISender: Equatable, Sendable {
    let bundleIdentifier: String

    /// The signing team, or nil for code signed without one.
    let teamIdentifier: String?

    /// The code directory hash in hex, which pins a sender that has no team.
    let codeHash: String?

    /// The name from the sender's own signed Info.plist, or its bundle identifier when that has none.
    let displayName: String

    /// Where an answer goes. It names a copy, not an identity, so senders compare equal without it.
    var replyAddress = ReplyAddress()

    init(bundleIdentifier: String, teamIdentifier: String?, codeHash: String?, displayName: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.codeHash = codeHash
        self.displayName = displayName ?? bundleIdentifier
    }

    /// The process that sent the event, from the audit token that authenticated it, and the bundle and URL
    /// schemes of the very code that was validated. Every address is equal to every other, so a sender's
    /// derived equality is its identity alone.
    struct ReplyAddress: Equatable, Sendable {
        var processIdentifier: pid_t?
        /// The login session the sender runs in, from the audit token that authenticated it; nil without a token.
        var auditSessionID: UInt32?
        /// The signing identifier of the validated code, which can differ from the bundle identifier.
        var signingIdentifier: String?
        /// The file name of the validated code's main executable, which differs from the bundle folder's name.
        var mainExecutableName: String?
        /// Whether the validated code is an Apple platform binary.
        var isPlatformBinary = false
        var bundleURL: URL?
        var urlSchemes: [String] = []

        static func == (_: Self, _: Self) -> Bool {
            true
        }
    }

    /// The sender of event, or nil when its code can't be found or validated.
    static func identify(from event: NSAppleEventDescriptor) -> SettingsURISender? {
        if let token = event.attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data, token.count == MemoryLayout<audit_token_t>.size {
            var sender = identify(guestAttributes: [kSecGuestAttributeAudit: token])
            // The PID of the process the token authenticated, not one the event merely claims.
            sender?.replyAddress.processIdentifier = pid(fromAuditToken: token)
            sender?.replyAddress.auditSessionID = auditSessionID(fromAuditToken: token)
            return sender
        }
        guard let pid = senderPID(from: event) else { return nil }
        var sender = identify(guestAttributes: [kSecGuestAttributePid: NSNumber(value: pid)])
        sender?.replyAddress.processIdentifier = pid
        return sender
    }

    /// The URL schemes a signed Info.plist declares.
    static func urlSchemes(inInfoPlist plist: [String: Any]?) -> [String] {
        let types = plist?["CFBundleURLTypes"] as? [[String: Any]] ?? []
        return types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    }

    /// The PID an audit token carries, in its sixth word, where audit_token_to_pid reads it.
    static func pid(fromAuditToken token: Data) -> pid_t? {
        guard token.count == MemoryLayout<audit_token_t>.size else { return nil }
        let pid = token.withUnsafeBytes { pid_t(bitPattern: $0.loadUnaligned(fromByteOffset: 5 * MemoryLayout<UInt32>.size, as: UInt32.self)) }
        return pid > 0 ? pid : nil
    }

    /// The audit session identifier an audit token carries, in its seventh word.
    static func auditSessionID(fromAuditToken token: Data) -> UInt32? {
        guard token.count == MemoryLayout<audit_token_t>.size else { return nil }
        return token.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 6 * MemoryLayout<UInt32>.size, as: UInt32.self) }
    }

    /// The signing identifier of the validated code, and the name of the program a path leads to: what the
    /// interpreter check reads.
    var signingIdentifier: String? { replyAddress.signingIdentifier }
    /// The main executable's name, else the name of the path the code was found at.
    var executableName: String? { replyAddress.mainExecutableName ?? replyAddress.bundleURL?.lastPathComponent }

    /// Whether the sender is a script host, shell or proxy: judged by its signing identifier, and for a bare tool by the name of
    /// its main executable.
    var isUnapprovable: Bool {
        // A program whose location is unknown is a bare tool, so its executable's name counts.
        SettingsURIApprovalGate.isUnapprovable(
            executableName: executableName, signingIdentifier: signingIdentifier, isAppBundle: replyAddress.bundleURL?.pathExtension == "app"
        )
    }

    /// Whether the sender is the Shortcuts app or its command-line tool: any shortcut a person runs can send through it.
    var runsShortcuts: Bool {
        (signingIdentifier ?? bundleIdentifier).hasPrefix("com.apple.shortcuts")
    }

    /// Whether the sender is a command-line tool, not an app: anything that runs the tool can use its approval.
    var isCommandLineTool: Bool {
        replyAddress.bundleURL.map { $0.pathExtension != "app" } ?? false
    }

    /// The Debug-only sender a `bundleId` parameter names, standing in for one whose sender detection failed. It is
    /// taken to be in this session: there is no event, so no token, to say otherwise.
    static func manual(bundleIdentifier: String) -> SettingsURISender {
        var sender = SettingsURISender(bundleIdentifier: bundleIdentifier, teamIdentifier: nil, codeHash: nil)
        sender.replyAddress.auditSessionID = SettingsURIApprovalGate.ownAuditSession
        return sender
    }

    /// The bundle identifier from the signed Info.plist, or the signing identifier for code
    /// without one, along with the team, code hash and the name the signed Info.plist gives.
    /// The team is kept only when teamIsAnchored: any signer can write a team into the code directory.
    static func identity(fromSigningInfo info: [String: Any], teamIsAnchored: Bool = false, isAppleSigned: @autoclosure () -> Bool = false) -> SettingsURISender? {
        let plist = info[kSecCodeInfoPList as String] as? [String: Any]
        let plistIdentifier = (plist?["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let signingIdentifier = (info[kSecCodeInfoIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let bundleIdentifier = plistIdentifier ?? signingIdentifier else {
            return nil
        }
        let team = teamIsAnchored ? AnchoredTeam.teamIdentifier(inSigningInformation: info) : nil
        let hash = (info[kSecCodeInfoUnique as String] as? Data).flatMap { $0.isEmpty ? nil : hexString($0) }
        let name = ["CFBundleDisplayName", "CFBundleName"].firstNonNil { key in
            (plist?[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        var sender = SettingsURISender(bundleIdentifier: bundleIdentifier, teamIdentifier: team, codeHash: hash, displayName: name)
        sender.replyAddress.urlSchemes = urlSchemes(inInfoPlist: plist)
        sender.replyAddress.signingIdentifier = signingIdentifier
        sender.replyAddress.mainExecutableName = (info[kSecCodeInfoMainExecutable as String] as? URL)?.lastPathComponent
        // The platform byte is the signer's to write, so it counts only under Apple's own anchor.
        // Apple's signature is checked only when the byte is set, and on the same code object the identity came from.
        sender.replyAddress.isPlatformBinary = ((info[kSecCodeInfoPlatformIdentifier as String] as? NSNumber)?.uint32Value ?? 0) != 0 && isAppleSigned()
        return sender
    }

    /// Whether this sender is the one a stored grant was made for. A grant with a team needs that
    /// team; a grant without one needs a sender without a team and the same code hash.
    func matchesGrant(storedTeamIdentifier: String?, storedCodeHash: String?) -> Bool {
        if let storedTeamIdentifier {
            return teamIdentifier == storedTeamIdentifier
        }
        guard teamIdentifier == nil, let storedCodeHash, let codeHash else {
            return false
        }
        return codeHash.caseInsensitiveCompare(storedCodeHash) == .orderedSame
    }

    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func identify(guestAttributes: [CFString: Any]) -> SettingsURISender? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, guestAttributes as CFDictionary, [], &code) == errSecSuccess, let code, SecCodeCheckValidity(code, [], nil) == errSecSuccess
        else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            return nil
        }
        var sender = identity(of: staticCode)
        // The bundle of the code just validated, held while it's in hand, so an answer goes to this copy.
        var path: CFURL?
        if SecCodeCopyPath(staticCode, [], &path) == errSecSuccess, let path {
            sender?.replyAddress.bundleURL = path as URL
        }
        return sender
    }

    /// The identity in the validated signature of the app at url, for an app the user picks by hand.
    static func identify(appAt url: URL) -> SettingsURISender? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
              SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess
        else {
            return nil
        }
        return identity(of: staticCode)
    }

    private static func identity(of staticCode: SecStaticCode) -> SettingsURISender? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let info = info as? [String: Any]
        else {
            return nil
        }
        let anchored = AnchoredTeam.teamIdentifier(inSigningInformation: info).map { AnchoredTeam.isAnchored(staticCode, toTeam: $0) } ?? false
        return identity(fromSigningInfo: info, teamIsAnchored: anchored, isAppleSigned: isAppleSigned(staticCode))
    }

    /// What Apple's own code satisfies. Not `anchor apple generic`: that also admits Developer ID and Apple Development
    /// certificates, which anyone can get, and would make the platform byte (the signer's to write) count again.
    static let appleAnchorRequirement = "anchor apple"

    /// Whether the code is signed by Apple: it satisfies `anchor apple`, which no other signer can make true.
    static func isAppleSigned(_ code: SecStaticCode) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(appleAnchorRequirement as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// The same for the code at a path; false when it can't be read.
    static func isAppleSigned(atPath path: String) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return isAppleSigned(code)
    }

    /// macOS 26 stores the sender PID as a UInt32 on arm64, so any integer type is read raw.
    private static func senderPID(from event: NSAppleEventDescriptor) -> pid_t? {
        event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr)).flatMap(pid(fromSenderDescriptor:))
    }

    /// The PID in a sender PID attribute, read raw from any integer type; nil when it isn't positive.
    static func pid(fromSenderDescriptor descriptor: NSAppleEventDescriptor) -> pid_t? {
        let integerTypes: Set<OSType> = [typeSInt16, typeSInt32, typeSInt64, typeUInt16, typeUInt32, typeUInt64]
        var pid: pid_t = 0
        if integerTypes.contains(descriptor.descriptorType) {
            let data = descriptor.data
            let copyCount = min(data.count, MemoryLayout<pid_t>.size)
            data.withUnsafeBytes { source in
                withUnsafeMutableBytes(of: &pid) { destination in
                    guard let sourceAddress = source.baseAddress, let destinationAddress = destination.baseAddress else {
                        return
                    }
                    memcpy(destinationAddress, sourceAddress, copyCount)
                }
            }
        } else {
            pid = descriptor.int32Value
        }
        return pid > 0 ? pid : nil
    }
}
