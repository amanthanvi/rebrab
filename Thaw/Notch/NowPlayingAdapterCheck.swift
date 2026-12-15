//
//  NowPlayingAdapterCheck.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying
import Security

/// The code check Now Playing runs before each adapter launch (ADR 0016 §4): the embedded
/// framework must carry this app's own team and `<bundle ID>.MediaRemoteAdapter`, and
/// `/usr/bin/perl` must be Apple's.
///
/// The team comes from the running code: `SecCodeCheckValidity` on `SecCodeCopySelf` must
/// pass first, so a bundle replaced or re-signed after launch fails
/// (`errSecCSStaticCodeChanged`) before its signing information is trusted. Only then may
/// the code-directory flags say the app is ad hoc (`kSecCodeSignatureAdhoc`), as every
/// `CODE_SIGNING_ALLOWED=NO` and `devrun.sh --ad-hoc` build is, which skips the check.
/// Anything else that goes wrong refuses every launch, which counts as a failed try.
enum NowPlayingAdapterCheck {
    /// What the running app's own signature says.
    struct SelfSignature: Equatable {
        /// `SecCodeCheckValidity` of the running code against its bundle.
        var validity: OSStatus
        /// `SecCodeCopySigningInformation` of the running code.
        var lookup: OSStatus
        /// The code-directory flags, `kSecCodeInfoFlags`. Read from the bundle, so trusted
        /// only once `validity` has passed.
        var flags: UInt32?
        var team: String?
    }

    enum Decision: Equatable {
        case skip
        case anchor(team: String)
        case refuse(String)
    }

    /// Skip for running ad hoc code, anchor to a validated team, refuse anything else.
    static func decide(_ signature: SelfSignature) -> Decision {
        guard signature.validity == errSecSuccess else {
            return .refuse("the running app's signature doesn't check out against its bundle (\(signature.validity))")
        }
        guard signature.lookup == errSecSuccess, let flags = signature.flags else {
            return .refuse("can't read the running app's signature (\(signature.lookup))")
        }
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 {
            return .skip
        }
        guard let team = signature.team, !team.isEmpty else {
            return .refuse("the running app's signature has no team")
        }
        return .anchor(team: team)
    }

    /// The check for `decision`, with the framework identifier derived from `bundleID`.
    static func check(for decision: Decision, bundleID: String?) -> AdapterCodeCheck {
        switch decision {
        case .skip:
            return .skipped
        case let .anchor(team):
            guard let bundleID else { return refusing("the running app has no bundle identifier") }
            return .signed(team: team, frameworkIdentifier: "\(bundleID).MediaRemoteAdapter")
        case let .refuse(reason):
            return refusing(reason)
        }
    }

    /// The check for this app. The running code is read once per launch.
    static func forThisApp() -> AdapterCodeCheck {
        check(for: thisApp, bundleID: Bundle.main.bundleIdentifier)
    }

    private static let thisApp = decide(readSelf())

    private static func refusing(_ reason: String) -> AdapterCodeCheck {
        AdapterCodeCheck { _ in throw AdapterCodeCheckError(subject: "the code check", reason: "refuses: \(reason)") }
    }

    private static func readSelf() -> SelfSignature {
        var code: SecCode?
        let copied = SecCodeCopySelf([], &code)
        guard copied == errSecSuccess, let code else {
            return SelfSignature(validity: copied, lookup: copied, flags: nil, team: nil)
        }
        // Checks the running code against its bundle's executable; resources aren't hashed,
        // so it is cheap and passes for linker-signed builds too.
        let validity = SecCodeCheckValidity(code, [], nil)
        var info: CFDictionary?
        // A running SecCode is also a SecStaticCode, as in C.
        let lookup = SecCodeCopySigningInformation(
            unsafeBitCast(code, to: SecStaticCode.self),
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &info
        )
        let values = info as? [String: Any]
        return SelfSignature(
            validity: validity,
            lookup: lookup,
            flags: (values?[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value,
            team: values?[kSecCodeInfoTeamIdentifier as String] as? String
        )
    }
}
