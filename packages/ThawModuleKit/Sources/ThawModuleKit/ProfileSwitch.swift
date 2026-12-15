//
//  ProfileSwitch.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// A profile switch Rebrab announces to its modules over the authenticated local socket, before and after
/// the layout changes. Each switch carries a stable switchID shared by its willApply and didApply pair.
public struct ProfileSwitch: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Equatable, Sendable {
        case willApply
        case didApply
    }

    public let switchID: UUID
    public let profileID: UUID
    public let profileName: String
    public let previousProfileID: UUID?
    public let previousProfileName: String?
    /// Only Triggers supplies this. Every manual profile switch remains independent.
    public let triggerEpoch: UUID?

    public init(
        switchID: UUID = UUID(),
        profileID: UUID,
        profileName: String,
        previousProfileID: UUID?,
        previousProfileName: String?,
        triggerEpoch: UUID? = nil
    ) {
        self.switchID = switchID
        self.profileID = profileID
        self.profileName = profileName
        self.previousProfileID = previousProfileID
        self.previousProfileName = previousProfileName
        self.triggerEpoch = triggerEpoch
    }
}

/// Values Rebrab hands a module when it launches one.
public enum ModuleLaunchEnvironment {
    /// The environment variable that holds the launching Rebrab's bundle ID.
    public static let hostBundleIdentifierKey = "THAW_HOST_BUNDLE_ID"

    /// The environment variable carrying the host event socket path as a locator hint.
    /// Authentication never trusts the path alone: the client verifies the host's kernel audit token.
    public static let hostSocketPathKey = "THAW_HOST_SOCKET"

    /// What sits between Rebrab's bundle ID and a module's identifier in the
    /// module's bundle ID, as in com.example.Thaw.module.triggers.
    public static let moduleBundleSeparator = ".module."

    /// The Rebrab a module belongs to. Rebrab passes its bundle ID at launch; a
    /// module opened by hand works it out from its own bundle ID.
    public static func hostBundleIdentifier(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> String? {
        if let host = environment[hostBundleIdentifierKey] {
            return host
        }
        guard let bundleIdentifier, let range = bundleIdentifier.range(of: moduleBundleSeparator) else {
            return nil
        }
        return String(bundleIdentifier[..<range.lowerBound])
    }

    /// The locator hint for the host's event socket, if Rebrab passed one at launch.
    public static func hostSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let value = environment[hostSocketPathKey]
        return value?.isEmpty == false ? value : nil
    }
}

/// The modules that come with Rebrab, by the identifier each declares in its
/// Info.plist. Scripts keeps the identifier automation from before it was
/// renamed, so saved choices still apply.
public enum ModuleIdentifier: String, CaseIterable, Codable, Hashable, Sendable {
    case scripts = "automation"
    case triggers
    case widgets
}
