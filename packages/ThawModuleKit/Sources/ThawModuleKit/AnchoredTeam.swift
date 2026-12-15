//
//  AnchoredTeam.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin.bsm.libbsm
import Foundation
import Security

/// The team that signed some code, believed only once an Apple-issued developer certificate for that
/// team vouches for it. Any signer can write a team into a signature, so the string alone proves nothing.
/// Rebrab uses this for the modules it launches and the apps that send it requests, and a module uses it
/// for the Rebrab it sends to.
public enum AnchoredTeam {
    /// What a module knows about its own signature, read from its running code.
    public enum OwnSigning: Equatable, Sendable {
        /// Signed by this team, anchored to Apple.
        case team(String)
        /// Signed without any team: an ad-hoc or unsigned test build.
        case noTeam
        /// A team is named but the signature doesn't check out, so nothing is trusted.
        case unverified
    }

    /// What a check of a running process found.
    public enum Check: Equatable, Sendable {
        case anchored(team: String)
        /// Why the process was refused, for the log.
        case refused(String)
    }

    /// The kernel-verified identity and code-signature properties of a local socket peer.
    public struct PeerIdentity: Equatable, Sendable {
        public let pid: pid_t
        public let euid: uid_t
        public let asid: au_asid_t
        public let pidVersion: Int32
        public let bundleIdentifier: String?
        public let bundleURL: URL?
        public let team: String?
        public let isCodeValid: Bool
        public let refusalReason: String?

        public init(
            pid: pid_t,
            euid: uid_t,
            asid: au_asid_t,
            pidVersion: Int32,
            bundleIdentifier: String?,
            bundleURL: URL?,
            team: String?,
            isCodeValid: Bool,
            refusalReason: String? = nil
        ) {
            self.pid = pid
            self.euid = euid
            self.asid = asid
            self.pidVersion = pidVersion
            self.bundleIdentifier = bundleIdentifier
            self.bundleURL = bundleURL
            self.team = team
            self.isCodeValid = isCodeValid
            self.refusalReason = refusalReason
        }
    }

    /// Reads the peer's kernel audit token from a connected AF_UNIX socket once via LOCAL_PEERTOKEN.
    public static func auditToken(ofSocket fd: Int32) -> Data? {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        let status = withUnsafeMutableBytes(of: &token) { raw in
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, raw.baseAddress, &length)
        }
        guard status == 0, length == socklen_t(MemoryLayout<audit_token_t>.size) else {
            return nil
        }
        return withUnsafeBytes(of: &token) { Data($0) }
    }

    /// This process's own audit session ID from Mach TASK_AUDIT_TOKEN.
    public static func ownAuditSessionID() -> au_asid_t? {
        ownToken().map(audit_token_to_asid)
    }

    /// The peer compares this to the host identity authenticated from the socket.
    public static func ownHostIncarnation() -> HostIncarnation? {
        guard let token = ownToken() else { return nil }
        let pid = audit_token_to_pid(token)
        return HostIncarnation(pid: pid, startTime: ModuleHostLink.Environment.processStartTime(pid), pidVersion: audit_token_to_pidversion(token))
    }

    private static func ownToken() -> audit_token_t? {
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return token
    }

    /// Validates a running peer process from its 32-byte kernel audit token.
    public static func ofAuditToken(_ tokenData: Data) -> PeerIdentity? {
        guard tokenData.count == MemoryLayout<audit_token_t>.size else { return nil }
        var token = audit_token_t()
        _ = withUnsafeMutableBytes(of: &token) { dst in
            tokenData.copyBytes(to: dst)
        }
        let pid = audit_token_to_pid(token)
        let euid = audit_token_to_euid(token)
        let asid = audit_token_to_asid(token)
        let pidVersion = audit_token_to_pidversion(token)

        var code: SecCode?
        let found = SecCodeCopyGuestWithAttributes(
            nil,
            [kSecGuestAttributeAudit: tokenData] as CFDictionary,
            [],
            &code
        )
        guard found == errSecSuccess, let code else {
            return PeerIdentity(
                pid: pid,
                euid: euid,
                asid: asid,
                pidVersion: pidVersion,
                bundleIdentifier: nil,
                bundleURL: nil,
                team: nil,
                isCodeValid: false,
                refusalReason: "code-not-found(\(found))"
            )
        }
        return peerIdentity(code: code, pid: pid, euid: euid, asid: asid, pidVersion: pidVersion)
    }

    private static func peerIdentity(
        code: SecCode,
        pid: pid_t,
        euid: uid_t,
        asid: au_asid_t,
        pidVersion: Int32
    ) -> PeerIdentity {
        let validity = SecCodeCheckValidity(code, [], nil)
        let codeValid = validity == errSecSuccess
        let bundleURL = path(of: code)
        guard let info = signingInformation(of: code) else {
            return PeerIdentity(
                pid: pid,
                euid: euid,
                asid: asid,
                pidVersion: pidVersion,
                bundleIdentifier: nil,
                bundleURL: bundleURL,
                team: nil,
                isCodeValid: false,
                refusalReason: "signing-info-unreadable"
            )
        }
        let plist = info[kSecCodeInfoPList as String] as? [String: Any]
        let plistID = (plist?["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let signingID = (info[kSecCodeInfoIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let bundleID = plistID ?? signingID

        var anchoredTeam: String?
        var refusalReason: String? = codeValid ? nil : "signature-invalid(\(validity))"
        if codeValid, let claimedTeam = teamIdentifier(inSigningInformation: info) {
            if let req = requirement(claimedTeam), SecCodeCheckValidity(code, [], req) == errSecSuccess {
                anchoredTeam = claimedTeam
            } else {
                refusalReason = "team-not-anchored"
            }
        }
        return PeerIdentity(
            pid: pid,
            euid: euid,
            asid: asid,
            pidVersion: pidVersion,
            bundleIdentifier: bundleID,
            bundleURL: bundleURL,
            team: anchoredTeam,
            isCodeValid: codeValid,
            refusalReason: refusalReason
        )
    }

    /// The requirement only an Apple-issued developer certificate for team satisfies, or nil when team
    /// isn't a team ID, so nothing a signer wrote can change the requirement's meaning.
    public static func requirementText(_ team: String) -> String? {
        guard team.wholeMatch(of: /[A-Z0-9]{10}/) != nil else { return nil }
        return #"anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
    }

    public static func requirement(_ team: String) -> SecRequirement? {
        var requirement: SecRequirement?
        guard let text = requirementText(team), SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else {
            return nil
        }
        return requirement
    }

    /// The team in signing information, or nil when it names none.
    public static func teamIdentifier(inSigningInformation info: [String: Any]) -> String? {
        (info[kSecCodeInfoTeamIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether the code on disk satisfies team's anchored requirement.
    public static func isAnchored(_ staticCode: SecStaticCode, toTeam team: String) -> Bool {
        guard let requirement = requirement(team) else { return false }
        return SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess
    }

    /// The anchored team of the app at url, once its whole signature checks out strictly: for code about
    /// to be launched, before any of it runs.
    public static func ofApp(at url: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess,
              let team = signingInformation(of: staticCode).flatMap(teamIdentifier(inSigningInformation:)),
              isAnchored(staticCode, toTeam: team)
        else { return nil }
        return team
    }

    /// The anchored team of the running process pid. It checks the process itself, not a bundle on disk, and
    /// without strict validation, so Finder's tags, labels and icons on the app don't count against it. The
    /// code that checks out must also be the app at bundleURL, signed as bundleIdentifier, when they're given.
    public static func ofProcess(_ pid: Int32, bundleURL: URL? = nil, bundleIdentifier: String? = nil) -> Check {
        var code: SecCode?
        let found = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary, [], &code)
        guard found == errSecSuccess, let code else { return .refused("its code can't be found (\(found))") }
        return hostCheck(
            validity: SecCodeCheckValidity(code, [], nil),
            info: { signingInformation(of: code) },
            teamValidity: { team in requirement(team).map { SecCodeCheckValidity(code, [], $0) } },
            path: { path(of: code) },
            bundleURL: bundleURL,
            bundleIdentifier: bundleIdentifier
        )
    }

    /// What a running host's signature allows. It is refused unless its code checks out and an Apple-issued
    /// certificate for the team it names vouches for it; when they're given, the code must also sit at
    /// bundleURL, through any symbolic link, and be signed as bundleIdentifier. Each refusal says why.
    /// - Parameters:
    ///   - validity: the running code's own check.
    ///   - teamValidity: the check against a team's anchored requirement, or nil when the team isn't a team ID.
    ///   - path: where the code that checked out sits, read only when bundleURL is given.
    static func hostCheck(
        validity: OSStatus,
        info: () -> [String: Any]?,
        teamValidity: (String) -> OSStatus?,
        path: () -> URL?,
        bundleURL: URL?,
        bundleIdentifier: String?
    ) -> Check {
        guard validity == errSecSuccess else { return .refused("its signature doesn't check out (\(validity))") }
        guard let info = info() else { return .refused("its signature can't be read") }
        guard let team = teamIdentifier(inSigningInformation: info) else { return .refused("it is signed without a team") }
        guard let anchored = teamValidity(team) else { return .refused("its team isn't a team ID") }
        guard anchored == errSecSuccess else { return .refused("its signature doesn't check out for its team (\(anchored))") }
        if let bundleURL {
            guard let path = path(), ModuleHostAddress.samePlace(path, bundleURL) else { return .refused("the code that checked out isn't the app at its bundle's place") }
        }
        if let bundleIdentifier, info[kSecCodeInfoIdentifier as String] as? String != bundleIdentifier {
            return .refused("its signature names another identifier")
        }
        return .anchored(team: team)
    }

    /// This process's own signature, read from its running code once that code checks out, so a file
    /// swapped in on disk after launch can't make a signed module read as one with no team.
    /// - Parameter isValid: the running code's own check; tests pass one to see it is asked.
    public static func ofThisProcess() -> OwnSigning {
        ofThisProcess(isValid: { SecCodeCheckValidity($0, [], nil) == errSecSuccess })
    }

    /// The same, with the running-code check passed in, for tests.
    static func ofThisProcess(isValid: (SecCode) -> Bool) -> OwnSigning {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return .unverified }
        return ownSigning(isValid: isValid(code), info: signingInformation(of: code)) { team in
            requirement(team).map { SecCodeCheckValidity(code, [], $0) == errSecSuccess } ?? false
        }
    }

    /// What a module's own signature allows. Nothing is trusted unless the running code checks out; only code
    /// that checks out and names no team at all reads as `.noTeam`.
    static func ownSigning(isValid: Bool, info: [String: Any]?, isAnchored: (String) -> Bool) -> OwnSigning {
        guard isValid, let info else { return .unverified }
        guard let team = teamIdentifier(inSigningInformation: info) else { return .noTeam }
        return isAnchored(team) ? .team(team) : .unverified
    }

    private static func path(of code: SecCode) -> URL? {
        var staticCode: SecStaticCode?
        var path: CFURL?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyPath(staticCode, [], &path) == errSecSuccess, let path
        else { return nil }
        return path as URL
    }

    private static func signingInformation(of code: SecCode) -> [String: Any]? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return signingInformation(of: staticCode)
    }

    private static func signingInformation(of staticCode: SecStaticCode) -> [String: Any]? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return info as? [String: Any]
    }
}
