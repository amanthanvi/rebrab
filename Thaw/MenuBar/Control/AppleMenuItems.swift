//
//  AppleMenuItems.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

/// A fixed allow-list. Several extras share a host, so a title on its own is not an identity.
/// In particular a generic SystemUIServer item cannot distinguish Time Machine from VPN.
nonisolated enum AppleMenuItems {
    static var hasConsent: Bool {
        Defaults.bool(forKey: .enableNativeAppHiding) && Defaults.bool(forKey: .enablePerAppAppleItems)
    }

    static let standardSwitches: Set<AppleMenuSwitch> = [.timeMachine, .siri, .weather]

    static var hasStandardConsent: Bool {
        !Defaults.bool(forKey: .enableNativeAppHiding) && Defaults.bool(forKey: .enableStandardAppleItems)
    }

    static func mayTemporarilyOpen(_ identifier: String) -> Bool {
        guard let item = identify(identifier) else { return false }
        return hasConsent || (hasStandardConsent && standardSwitches.contains(item))
    }

    /// The assessment assertion cannot control one extra on SystemUIServer.
    /// Never let a saved assignment for a sibling take the entire host off the bar.
    static func requiresIndividualSwitch(_ identifier: String) -> Bool {
        guard let (owner, _) = MenuBarItemTag.persistentIdentifierParts(identifier) else { return false }
        return owner == "com.apple.systemuiserver" || owner == "com.apple.controlcenter" || identify(identifier) == .timeMachine
    }

    private static let names: [String: AppleMenuSwitch] = [
        "Siri": .siri, "com.apple.menuextra.siri": .siri, "SystemStatusItem.Siri": .siri,
        "Spotlight": .spotlight, "com.apple.menuextra.spotlight": .spotlight, "SystemStatusItem.Spotlight": .spotlight,
        "TimeMachine": .timeMachine, "com.apple.menuextra.TimeMachine": .timeMachine, "SystemStatusItem.TimeMachine": .timeMachine,
        "TimeMachineMenuExtra.TMMenuExtraHost": .timeMachine, "TimeMachine.TMMenuExtraHost": .timeMachine,
        "Weather": .weather, "com.apple.menuextra.weather": .weather, "com.apple.weather.menu": .weather,
        "TextInput": .textInput, "com.apple.menuextra.textinput": .textInput,
        "VPN": .vpn, "com.apple.menuextra.vpn": .vpn, "SystemStatusItem.VPN": .vpn,
    ]

    private static let dedicated: [String: AppleMenuSwitch] = [
        "com.apple.Siri": .siri, "com.apple.Spotlight": .spotlight, "com.apple.weather.menu": .weather,
        "com.apple.TextInputMenuAgent": .textInput,
    ]

    static func identify(_ identifier: String) -> AppleMenuSwitch? {
        guard let (owner, title) = MenuBarItemTag.persistentIdentifierParts(identifier) else { return nil }
        if let expected = dedicated[owner] {
            return title == "Item-0" || names[title] == expected ? expected : nil
        }
        guard isSharedHost(owner) else { return nil }
        return names[title]
    }

    /// A re-published alias inherits the original's section. The more restrictive section
    /// wins for concealed aliases. An explicitly visible item retains its assignment.
    static func sections(of item: AppleMenuSwitch, in assignment: [String: MenuBarSectionName]) -> Set<MenuBarSectionName> {
        Set(assignment.compactMap { identify($0.key) == item ? $0.value : nil })
    }

    static func section(for identifier: String, in assignment: [String: MenuBarSectionName]) -> MenuBarSectionName? {
        guard let item = identify(identifier) else { return nil }
        return section(for: item, identifier: identifier, in: assignment)
    }

    static func section(for item: AppleMenuSwitch, identifier: String, in assignment: [String: MenuBarSectionName]) -> MenuBarSectionName? {
        if assignment[identifier] == .visible { return .visible }
        let aliases = sections(of: item, in: assignment)
        if aliases.contains(.alwaysHidden) { return .alwaysHidden }
        if aliases.contains(.hidden) { return .hidden }
        return aliases.first
    }

    /// A second instance of the same name is not independently addressable by one switch.
    /// A suffix can disqualify a match, never establish one.
    static func ambiguousSwitch(_ identifier: String) -> AppleMenuSwitch? {
        guard let colon = identifier.lastIndex(of: ":"), let number = Int(identifier[identifier.index(after: colon)...]), number > 0 else { return nil }
        return identify(String(identifier[..<colon]))
    }

    /// A recovery selection can include both regular bundle IDs and Apple items. A colon
    /// cannot be part of a bundle ID, even when the tracked list names the item's host.
    static func recoveryID(_ item: AppleMenuSwitch) -> String { "apple-item:" + item.rawValue }

    static func recoverySwitch(_ identifier: String) -> AppleMenuSwitch? {
        AppleMenuSwitch.allCases.first { recoveryID($0) == identifier }
    }

    static func name(_ item: AppleMenuSwitch) -> String {
        switch item {
        case .siri: String(localized: "Siri")
        case .spotlight: String(localized: "Spotlight")
        case .timeMachine: String(localized: "Time Machine")
        case .textInput: String(localized: "Input menu")
        case .vpn: String(localized: "VPN")
        case .weather: String(localized: "Weather")
        }
    }

    static func isSharedHost(_ owner: String) -> Bool {
        owner == SharedConstants.menuBarHostingBundleID || owner == "com.apple.systemuiserver" || owner == "com.apple.controlcenter"
    }

    /// These processes must never be switched off as a whole through trackedApplications.
    static func isSwitchHost(_ owner: String) -> Bool {
        isSharedHost(owner) || dedicated[owner] != nil
    }
}

/// Per-app applies a system switch only when every alias of that switch agrees.
/// Which identifiers are concealed is derived from confirmed writes, never from the requested set alone.
nonisolated struct AppleItemPlan: Equatable, Sendable {
    private(set) var identifiers: [AppleMenuSwitch: Set<String>] = [:]
    var observed: Set<AppleMenuSwitch> = []

    var requested: Set<AppleMenuSwitch> { Set(identifiers.keys) }
    var concealed: Set<String> { Set(identifiers.values.joined()) }

    // A live observation is evidence for the next write, not a change to the requested layout.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identifiers == rhs.identifiers
    }

    init() {}

    init(assignment: [String: MenuBarSectionName], concealed: Set<MenuBarSectionName>, presenting: Set<String>) {
        var shown = Set(presenting.compactMap(AppleMenuItems.identify))
        for (identifier, section) in assignment {
            guard let item = AppleMenuItems.identify(identifier) else {
                if let duplicate = AppleMenuItems.ambiguousSwitch(identifier) { shown.insert(duplicate) }
                continue
            }
            if concealed.contains(section), !presenting.contains(identifier) {
                identifiers[item, default: []].insert(identifier)
            } else {
                shown.insert(item)
            }
        }
        for item in shown { identifiers[item] = nil }
    }

    /// An ordinary press or reveal cannot consent to permanently restoring a
    /// switch in a mode that won't be able to hide it again.
    static func assignedHides(in assignment: [String: MenuBarSectionName]) -> Set<AppleMenuSwitch> {
        Self(assignment: assignment, concealed: [.hidden, .alwaysHidden], presenting: []).requested
    }

    /// A reveal of one section cannot open an alias in another, locked section.
    /// A grant authorizes one switch, never all the switches of a shared host.
    mutating func protect(
        assignment: [String: MenuBarSectionName],
        locked: Set<MenuBarSectionName>,
        opened: Set<String>
    ) -> Set<AppleMenuSwitch> {
        let protected = Set(assignment.compactMap { locked.contains($0.value) ? AppleMenuItems.identify($0.key) : nil })
        let candidates = Self(assignment: assignment, concealed: [.hidden, .alwaysHidden], presenting: opened)
        for (item, aliases) in candidates.identifiers where protected.contains(item) {
            identifiers[item] = aliases
        }
        return protected.intersection(candidates.requested)
    }

    func restricted(to verified: Set<AppleMenuSwitch>) -> Self {
        var result = self
        result.identifiers = identifiers.filter { verified.contains($0.key) }
        result.observed.formIntersection(verified)
        return result
    }
}

extension RebrabSectionController {
    /// A retained snapshot can name a still running SystemUIServer and yet
    /// describe a different extra. Only the original walk can attest identity.
    func noteAppleWalk(_ items: [MenuBarItem]) {
        ownerlessInputs.walkedAppleKeys = Self.walkedAppleKeys(items)
    }

    private static func walkedAppleKeys(_ items: [MenuBarItem]) -> Set<String> {
        let candidates = items.filter { $0.tag.isSystemItem || $0.tag.namespace.bundleIdentifier.map(AppleMenuItems.isSwitchHost) == true }
        let listed = MenuBarItemAXProvider.listedOnly(in: candidates).listed
        return Set(candidates.compactMap { item in
            guard item.isOnScreen, !isOwnerless(item), !listed.contains(item.canonicalIdentifier),
                  AppleMenuItems.identify(item.canonicalIdentifier) != nil else { return nil }
            return item.canonicalIdentifier
        })
    }

    var observedAppleSwitches: Set<AppleMenuSwitch> {
        let keys = ownerlessInputs.walkedAppleKeys ?? Self.walkedAppleKeys(context?.liveItems ?? [])
        return Set(keys.compactMap(AppleMenuItems.identify))
    }

    /// The first plan at launch can run before the first walk. Apply again
    /// when an assigned original first appears, never on every cache tick.
    func reconcileAppleArrivals(_ items: [MenuBarItem]) {
        guard let walked = ownerlessInputs.walkedAppleKeys else { return }
        let accepted = walked.isEmpty ? [] : walked.intersection(items.map(\.canonicalIdentifier))
        let arrivals = accepted.subtracting(ownerlessInputs.publishedAppleKeys)
        ownerlessInputs.publishedAppleKeys = accepted
        guard !arrivals.isEmpty, !isEndingSession,
              arrivals.contains(where: { AppleMenuItems.mayTemporarilyOpen($0) && section(for: $0) != .visible }) else { return }
        scheduleApply()
    }
}
