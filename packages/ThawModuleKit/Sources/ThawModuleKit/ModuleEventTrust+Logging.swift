//
//  ModuleEventTrust+Logging.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Public-log tokens for the module event channel (W-LOGS). A refusal is logged as a fixed token, never as
/// text that came from a peer, a path or a bundle.
extension ModuleEventTrust {
    /// The refusals the trust checks and `AnchoredTeam` name, logged as they are.
    static let refusalLogTokens: Set<String> = [
        "audit-token-unreadable",
        "host-audit-token-unreadable",
        "host-bundle-id-mismatch",
        "host-not-enclosing-app",
        "host-not-team-signed",
        "host-pid-mismatch",
        "host-process-boundary-mismatch",
        "host-signature-invalid",
        "host-team-untrusted",
        "module-disabled",
        "peer-bundle-id-mismatch",
        "peer-bundle-url-mismatch-with-tracked",
        "peer-bundle-url-missing",
        "peer-not-bundled-copy",
        "peer-pid-mismatch-with-tracked",
        "peer-process-boundary-mismatch",
        "peer-start-time-mismatch",
        "peer-team-mismatch",
        "signing-info-unreadable",
        "team-not-anchored",
    ]

    /// A refusal reason for public logs: a known token as it is, the signature check's two status forms
    /// with their `OSStatus`, and anything else as `other`.
    static func refusalLogToken(_ reason: String) -> String {
        if refusalLogTokens.contains(reason) { return reason }
        for prefix in ["code-not-found(", "signature-invalid("] where reason.hasPrefix(prefix) && reason.hasSuffix(")") {
            if let status = Int32(reason.dropFirst(prefix.count).dropLast()) {
                return "\(prefix)\(status))"
            }
        }
        return "other"
    }
}

extension ModuleEventTrust.Decision {
    /// The decision for public logs.
    var logToken: String {
        switch self {
        case .allow: "allow"
        case let .deny(reason): ModuleEventTrust.refusalLogToken(reason)
        }
    }
}

extension ModuleEventTrust.ClientDecision {
    /// The decision for public logs.
    var logToken: String {
        switch self {
        case .allow: "allow"
        case let .deny(reason): ModuleEventTrust.refusalLogToken(reason)
        }
    }
}

extension ModuleEventServer.PeerAuthOutcome {
    /// The outcome for public logs.
    var logToken: String {
        switch self {
        case .allow: "allow"
        case let .deny(reason): ModuleEventTrust.refusalLogToken(reason)
        }
    }
}
