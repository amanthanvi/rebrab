//
//  ModuleHost+Logging.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//

import Foundation
import ThawModuleKit

/// Public-log tokens for the module host (W-LOGS). `DiagLog` writes every message to the unified log as
/// public, so a module is named by its built-in identifier and a refusal by a fixed token, never by a
/// bundle path, a bundle's own identifier or text a link sent.
extension ModuleHost {
    /// A module that comes with Rebrab by its identifier; anything else, such as an identifier a
    /// `rebrab://` link named or a bundle Rebrab doesn't ship, as `other`.
    nonisolated static func moduleLogToken(_ identifier: String) -> String {
        ModuleIdentifier(rawValue: identifier)?.rawValue ?? "other"
    }

    /// Why the post-launch check refused a module: the host's own checks by name, and the signature
    /// check's refusal as `signature-refused`, with its Security status when its text ends in one.
    nonisolated static func verificationRefusalLogToken(_ reason: String) -> String {
        switch reason {
        case "missing-executable-path", "executable-outside-bundle", "team-mismatch":
            return reason
        default:
            guard reason.hasSuffix(")"), let open = reason.lastIndex(of: "("),
                  let status = Int(reason[reason.index(after: open) ..< reason.index(before: reason.endIndex)])
            else { return "signature-refused" }
            return "signature-refused(\(status))"
        }
    }
}

extension ModuleLaunchVerdict {
    /// The verdict for public logs.
    nonisolated var logToken: String {
        switch self {
        case .launch: "launch"
        case .notAModule: "not-a-module"
        case .untrusted: "untrusted"
        case let .needsNewerThaw(requiredAPIVersion): "needs-api-\(requiredAPIVersion)"
        }
    }
}
