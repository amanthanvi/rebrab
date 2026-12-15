//
//  MacOSDefaultsPreset.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The built-in macOS Defaults profile (PRF-016): the current setup with only macOS's own items
/// left in Visible, such as for a screen recording. It is saved as an ordinary profile and applied
/// through the profile apply path, so it writes nothing itself.
///
/// - Apple's items (any `com.apple.` namespace, MenuBarAgent's included) in Hidden move to the
///   left end of Visible, beside Rebrab's own items there.
/// - Other apps' items in Visible move to the right end of Hidden, keeping their order.
/// - Always Hidden, Rebrab's own items and anything the preset can't read stay where they are.
nonisolated enum MacOSDefaultsPreset {
    static var name: String {
        String(localized: "macOS Defaults")
    }

    static func content(from base: ProfileContent) -> ProfileContent {
        var content = base
        content.menuBarLayout = layout(from: base.menuBarLayout)
        return content
    }

    static func layout(from base: MenuBarLayoutSnapshot) -> MenuBarLayoutSnapshot {
        var order = base.itemOrder ?? base.savedSectionOrder
        let visible = order[MenuBarSectionName.visible.rawValue] ?? []
        let hidden = order[MenuBarSectionName.hidden.rawValue] ?? []
        let staying = visible.filter { owner(of: $0) != .otherApp }
        let ownLeading = staying.prefix { owner(of: $0) == .rebrab }
        let raised = hidden.filter { owner(of: $0) == .apple }
        order[MenuBarSectionName.visible.rawValue] = Array(ownLeading) + raised + staying.dropFirst(ownLeading.count)
        order[MenuBarSectionName.hidden.rawValue] = hidden.filter { owner(of: $0) != .apple }
            + visible.filter { owner(of: $0) == .otherApp }

        var layout = base
        layout.itemOrder = order
        // A capture keeps the two orders the same, and the apply needs them to agree.
        layout.savedSectionOrder = order
        var sectionMap = base.itemSectionMap ?? [:]
        for (section, identifiers) in order {
            for identifier in identifiers {
                sectionMap[identifier] = section
            }
        }
        layout.itemSectionMap = sectionMap
        // An Apple app pinned to Hidden would hide its items again.
        layout.pinnedHiddenBundleIDs = base.pinnedHiddenBundleIDs.filter { !SharedConstants.isAppleBundleIdentifier($0) }
        return layout
    }

    private enum Owner {
        case apple
        case rebrab
        case otherApp
        case unknown
    }

    private static func owner(of identifier: String) -> Owner {
        guard let namespace = MenuBarItemTag.persistentIdentifierParts(identifier)?.namespace, !namespace.isEmpty else {
            return .unknown
        }
        if SharedConstants.isAppleBundleIdentifier(namespace) {
            return .apple
        }
        if namespace == MenuBarItemTag.Namespace.thaw.description {
            return .rebrab
        }
        return .otherApp
    }
}

extension ProfileManager {
    /// Captures the current app state and saves it as a named profile.
    ///
    /// - Returns: The identifier of the newly created profile.
    @discardableResult
    func saveProfile(name: String, from appState: AppState) throws -> UUID {
        try saveProfile(name: name, content: capturedContent(from: appState))
    }

    /// Saves the macOS Defaults preset, built from the current setup, as a new profile. Applying
    /// it is left to the person, through the usual apply.
    func saveMacOSDefaultsProfile(from appState: AppState) throws -> UUID {
        try saveProfile(name: MacOSDefaultsPreset.name, content: MacOSDefaultsPreset.content(from: capturedContent(from: appState)))
    }
}
