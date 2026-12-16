//
//  SaneBarImporter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// Builds a Rebrab import from a SaneBar settings export (Settings > General > Export Settings).
///
/// The export is JSON: an archive with a format version (1 or 2), when it was exported and the
/// settings by name, or an older export that is the settings alone. SaneBar's saved profiles,
/// layout snapshot, custom icons and authentication settings are named in the report and never read.
nonisolated enum SaneBarImporter {
    static let supportedVersions = 1 ... 2
    static let profileName = "SaneBar"

    /// Keys of a SaneBar export's settings; one of them marks the file as SaneBar's.
    static let fingerprintKeys = [
        "autoRehide", "rehideDelay", "showOnHover", "showOnScroll", "showOnClick", "hoverDelay",
        "menuBarAppearance", "hideAllOtherMenuBarItems", "hideAllOtherVisibleItemIds", "alwaysHiddenSectionEnabled",
    ]

    /// The most items read from the visible-items list.
    static let maxItems = ProfileImportPolicy.maxIdentifiersPerSection

    static func makeImport(exportFile data: Data, base: ProfileContent? = nil) throws -> MenuBarAppImport {
        let root = try MenuBarAppImportFiles.jsonObject(data)
        // An archive wraps the settings; an older export is the settings themselves.
        let isArchive = root["settings"] is [String: Any]
        guard let settings = (root["settings"] as? [String: Any]) ?? (fingerprintKeys.contains { root[$0] != nil } ? root : nil) else {
            throw MenuBarAppImportError.notThisApp(.saneBar)
        }
        let version = isArchive ? (Bartender7Values.int(root["version"]) ?? 1) : 1
        guard supportedVersions.contains(version) else {
            throw MenuBarAppImportError.unsupportedVersion(.saneBar, version)
        }
        guard fingerprintKeys.contains(where: { settings[$0] != nil }) else {
            throw MenuBarAppImportError.notThisApp(.saneBar)
        }

        let base = base ?? Bartender7ProfileTemplate.defaultBase
        let read = SaneBarSettings(settings: settings, general: base.generalSettings, advanced: base.advancedSettings)
        var report = read.report
        var consumed = read.consumedKeys
        var content = base
        content.generalSettings = read.general
        content.advancedSettings = read.advanced
        read.bar.apply(to: &content)
        content.storesAlwaysHiddenSection = true

        consumed.formUnion(["hideAllOtherMenuBarItems", "hideAllOtherVisibleItemIds", "alwaysHiddenPinnedItemIds", "menuBarAppearance"])
        content.menuBarLayout = layout(settings: settings, base: base.menuBarLayout, report: &report)
        if content.menuBarLayout.itemOrder?["alwaysHidden"]?.isEmpty == false {
            content.advancedSettings.enableAlwaysHiddenSection = true
        }
        if let stored = settings["menuBarAppearance"] {
            content.appearanceConfiguration = appearance(stored, over: base.appearanceConfiguration, report: &report)
        }
        content.automation = nil

        ImportLeftovers.report(keys: settings.keys, consumed: consumed, isBookkeeping: { _ in false }, into: &report)
        if isArchive {
            reportArchiveExtras(root, into: &report)
        }
        let entry = ProfileExportEntry(profile: Profile(name: profileName, content: content))
        report.imported(.presets, profileName)
        let setsLayout = content.menuBarLayout.itemOrder != base.menuBarLayout.itemOrder
            || content.menuBarLayout.savedSectionOrder != base.menuBarLayout.savedSectionOrder
        return MenuBarAppImport(
            source: .saneBar,
            bundle: ProfileExportBundle(entries: [entry]),
            selectedProfileIndex: 0,
            setsLayout: setsLayout,
            report: report
        )
    }

    /// What an archive holds beside the settings, which the import never reads.
    private static func reportArchiveExtras(_ root: [String: Any], into report: inout Bartender7ImportReport) {
        let extras: [(key: String, area: Bartender7ImportReport.Area, reason: Bartender7ImportReason)] = [
            ("savedProfiles", .presets, .saneBarProfiles),
            ("layoutSnapshot", .layout, .saneBarSnapshot),
            ("customIconSnapshot", .styling, .iconChoices),
        ]
        for extra in extras where root[extra.key] != nil {
            report.notImported(extra.area, extra.key, reason: extra.reason)
        }
        let known = Set(extras.map(\.key)).union(["version", "exportedAt", "settings"])
        ImportLeftovers.report(keys: root.keys, consumed: known, isBookkeeping: { _ in false }, into: &report)
    }

    // MARK: Layout

    /// SaneBar's Hide all other items keeps the listed items visible and hides the rest, and
    /// its pinned items go to Always Hidden. Against Rebrab's current layout that moves every
    /// other known item to Hidden, in the order it already had, and sends new items there too.
    private static func layout(
        settings: [String: Any],
        base: MenuBarLayoutSnapshot,
        report: inout Bartender7ImportReport
    ) -> MenuBarLayoutSnapshot {
        let hidesOthers = Bartender7Values.bool(settings["hideAllOtherMenuBarItems"]) == true
        let listed = Bartender7Values.strings(settings["hideAllOtherVisibleItemIds"])
        if !hidesOthers, !listed.isEmpty {
            report.notImported(.layout, "hideAllOtherVisibleItemIds", reason: .hideOthersOff)
        }
        let visibleItems = hidesOthers ? identifiedItems(listed, unnamedReason: .unnamedVisibleItem, report: &report) : []
        // An entry SaneBar names only by app or position can't be matched to one item, so every item of
        // that app stays in the section it is in now rather than being swept to Hidden.
        // The same goes for an unresolved pinned entry: SaneBar wants some item of that app in Always Hidden, and which one is unknown.
        let pinnedKeys = Bartender7Values.strings(settings["alwaysHiddenPinnedItemIds"])
        let unresolvedApps = Set((hidesOthers ? listed : []).prefix(maxItems).filter { identifier(for: $0) == nil }.compactMap(bundleID(ofUnresolved:)))
            .union(pinnedKeys.prefix(maxItems).filter { identifier(for: $0) == nil }.compactMap(bundleID(ofUnresolved:)))
        let pinnedItems = identifiedItems(pinnedKeys, unnamedReason: .unnamedPinnedItem, report: &report)
        let visible = visibleItems.map(\.identifier)
        let pinned = pinnedItems.map(\.identifier)
        guard hidesOthers || !pinned.isEmpty else { return base }

        var snapshot = base
        let previous = base.itemOrder ?? base.savedSectionOrder
        let (kept, pinnedSet) = (Set(visible), Set(pinned))
        for item in visibleItems where !pinnedSet.contains(item.identifier) {
            report.imported(.layout, item.key, note: MenuBarSectionName.visible.localized)
        }
        for item in pinnedItems {
            report.imported(.layout, item.key, note: MenuBarSectionName.alwaysHidden.localized)
        }
        let stays = { (identifier: String) in unresolvedApps.contains(String(identifier.prefix { $0 != ":" })) }
        let previousVisible = previous["visible"] ?? []
        let visibleOut = hidesOthers
            ? (visible + previousVisible.filter(stays)).filter { !pinnedSet.contains($0) }
            : previousVisible.filter { !pinnedSet.contains($0) }
        let hiddenPool = hidesOthers ? previousVisible.filter { !stays($0) } + (previous["hidden"] ?? []) : (previous["hidden"] ?? [])
        let hiddenOut = hiddenPool.filter { !kept.contains($0) && !pinnedSet.contains($0) }
        let alwaysOut = pinned + (previous["alwaysHidden"] ?? []).filter { !kept.contains($0) && !pinnedSet.contains($0) }

        var order = [String: [String]]()
        for (section, identifiers) in [("visible", visibleOut), ("hidden", hiddenOut), ("alwaysHidden", alwaysOut)] where !identifiers.isEmpty {
            order[section] = unique(identifiers).prefix(ProfileImportPolicy.maxIdentifiersPerSection).map(\.self)
        }
        snapshot.savedSectionOrder = order
        snapshot.itemOrder = order
        snapshot.itemSectionMap = Dictionary(
            order.flatMap { section, identifiers in identifiers.map { ($0, section) } },
            uniquingKeysWith: { first, _ in first }
        )
        snapshot.pinnedHiddenBundleIDs = []
        snapshot.pinnedAlwaysHiddenBundleIDs = []
        if hidesOthers {
            snapshot.newItemsPlacement = MenuBarItemManager.NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: nil, relation: .sectionDefault)
            report.imported(.layout, .literal("hide all other items"), note: "Items Rebrab already knows move to Hidden; new items land there")
        }
        return snapshot
    }

    private static func identifiedItems(
        _ keys: [String],
        unnamedReason: Bartender7ImportReason,
        report: inout Bartender7ImportReport
    ) -> [(key: String, identifier: String)] {
        var seen = Set<String>()
        var items = [(key: String, identifier: String)]()
        for key in keys.prefix(maxItems) {
            guard let identifier = identifier(for: key) else {
                report.notImported(.layout, key, reason: unnamedReason)
                continue
            }
            guard seen.insert(identifier).inserted else { continue }
            items.append((key, identifier))
        }
        return items
    }

    /// The app an unresolved entry names: the part before "::", or the whole entry when it is a bare bundle identifier.
    private static func bundleID(ofUnresolved key: String) -> String? {
        let app = key.range(of: "::").map { String(key[..<$0.lowerBound]) } ?? key
        return Bartender7Values.isBundleID(app) ? app : nil
    }

    private static func unique(_ identifiers: [String]) -> [String] {
        var seen = Set<String>()
        return identifiers.filter { seen.insert($0).inserted }
    }

    /// SaneBar names a menu extra by its Apple identifier (com.apple.menuextra.*) and another
    /// app's item as <bundle identifier>::axid:<accessibility identifier>. Items it names only by
    /// app or by position (<bundle identifier>::statusItem:<index>) have no name Rebrab can match.
    static func identifier(for key: String) -> String? {
        guard key.count <= 512 else { return nil }
        if key.hasPrefix("com.apple.menuextra.") {
            return Bartender7ItemKey.item(namespace: SharedConstants.menuBarHostingBundleID, title: key).rebrabIdentifier
        }
        guard let range = key.range(of: "::axid:") else { return nil }
        let namespace = String(key[..<range.lowerBound])
        let title = String(key[range.upperBound...])
        guard Bartender7Values.isBundleID(namespace), !title.isEmpty else { return nil }
        return Bartender7ItemKey.item(namespace: namespace, title: title).rebrabIdentifier
    }

    // MARK: Appearance

    /// SaneBar's appearance applies only while its switch is on. Its light and dark tints
    /// become Rebrab's light and dark colors, and a rounded bar becomes the full shape.
    private static func appearance(
        _ stored: Any,
        over base: MenuBarAppearanceConfigurationV2,
        report: inout Bartender7ImportReport
    ) -> MenuBarAppearanceConfigurationV2 {
        guard let fields = Bartender7Values.dictionary(stored) else {
            report.notImported(.styling, "menuBarAppearance", reason: .unreadable)
            return base
        }
        guard Bartender7Values.bool(fields["isEnabled"]) == true else {
            report.notImported(.styling, "menuBarAppearance", reason: .appearanceOff)
            return base
        }
        let known: Set<String> = [
            "isEnabled", "useLiquidGlass", "tintColor", "tintOpacity", "tintColorDark", "tintOpacityDark",
            "hasShadow", "hasBorder", "borderColor", "borderWidth", "hasRoundedCorners",
        ]
        for key in fields.keys.sorted() where !known.contains(key) {
            report.notImported(.styling, "menuBarAppearance.\(key)", reason: .noEquivalent)
        }
        let glass = Bartender7Values.bool(fields["useLiquidGlass"]) ?? false
        let shared = Tint(
            isGlass: glass,
            hasShadow: Bartender7Values.bool(fields["hasShadow"]) ?? false,
            hasBorder: Bartender7Values.bool(fields["hasBorder"]) ?? false,
            borderColor: (fields["borderColor"] as? String).flatMap(cgColor),
            borderWidth: Bartender7Values.double(fields["borderWidth"])
        )
        var light = shared
        light.color = (fields["tintColor"] as? String).flatMap(cgColor)
        light.opacity = Bartender7Values.double(fields["tintOpacity"])
        var dark = shared
        dark.color = (fields["tintColorDark"] as? String).flatMap(cgColor)
        dark.opacity = Bartender7Values.double(fields["tintOpacityDark"])

        var configuration = base
        configuration.lightModeConfiguration = light.overlay(base.lightModeConfiguration)
        configuration.darkModeConfiguration = dark.overlay(base.darkModeConfiguration)
        configuration.staticConfiguration = light.overlay(base.staticConfiguration)
        configuration.isDynamic = true
        configuration.shapeKind = Bartender7Values.bool(fields["hasRoundedCorners"]) == true ? .full : .noShape
        // The compiler skips the catalog keys of bare literals in a conditional expression.
        let tint = glass ? LocalizedStringResource("Liquid Glass") : LocalizedStringResource("solid color")
        report.imported(.styling, .literal("menu bar tint, border and shadow"), note: tint)
        if configuration.shapeKind == .full {
            report.imported(.styling, .literal("menu bar shape"), note: "Rebrab's closest shape; corner sizes stay as Rebrab has them")
        }
        return configuration
    }

    /// One mode's look, laid over Rebrab's own.
    private struct Tint {
        var isGlass: Bool
        var hasShadow: Bool
        var hasBorder: Bool
        var borderColor: CGColor?
        var borderWidth: Double?
        var color: CGColor?
        var opacity: Double?

        func overlay(_ base: MenuBarAppearancePartialConfiguration) -> MenuBarAppearancePartialConfiguration {
            var partial = base
            if let color {
                partial.tintColor = color
            }
            if let opacity {
                partial.tintOpacity = opacity.clamped(to: 0 ... 1)
            }
            partial.tintKind = isGlass ? .glass : .solid
            partial.hasShadow = hasShadow
            partial.hasBorder = hasBorder
            if let borderColor {
                partial.borderColor = borderColor
            }
            if let borderWidth {
                partial.borderWidth = borderWidth.clamped(to: 0 ... 10)
            }
            return partial
        }
    }

    /// A color written as #RRGGBB or #RRGGBBAA.
    static func cgColor(_ text: String) -> CGColor? {
        guard text.first == "#", text.utf8.count == 7 || text.utf8.count == 9,
              let value = UInt64(text.dropFirst(), radix: 16)
        else { return nil }
        let hasAlpha = text.utf8.count == 9
        let shift: UInt64 = hasAlpha ? 8 : 0
        let red = Double((value >> (16 + shift)) & 0xFF) / 255
        let green = Double((value >> (8 + shift)) & 0xFF) / 255
        let blue = Double((value >> shift) & 0xFF) / 255
        let alpha = hasAlpha ? Double(value & 0xFF) / 255 : 1
        return CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}
