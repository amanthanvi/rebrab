//
//  LayoutBanner.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Algorithms
import AppKit
import MenuBarModel

/// The one warning the Layout pane shows above its bars.
///
/// Several can be true at once, and stacked they push the bars off the first screen. The pane shows the
/// most serious and leaves the rest until it is dealt with.
nonisolated enum LayoutBanner: Equatable {
    /// macOS has Thaw switched off in its menu bar settings, so nothing in the pane can work.
    case deniedBySystem
    /// Accessibility went off while Rebrab ran (ONB-016): no item can be listed, opened or moved until it's back. It ranks
    /// below macOS's own switch, which stops everything, and above everything about some items.
    case accessibilityOff
    /// Some running apps' items cannot be read.
    case outOfReach
    /// macOS is hiding items behind its own overflow arrow because the bar has no room for them.
    case outOfRoom
    /// macOS keeps Rebrab's own icon registered but isn't drawing it (ControlRegistration.parked). It ranks below the warnings
    /// about other items: the pane still arranges them, and the notice only says why the icon is gone and what still works.
    case iconNotDrawn
    /// Running apps switched off in System Settings › Menu Bar, by someone other than Rebrab: macOS keeps
    /// their items off the bar, and Rebrab can't show them. It ranks below out of reach and out of room, which
    /// break items Rebrab arranges, since someone may well want these apps off; each app's warning can be
    /// dismissed (SystemSwitchDismissals).
    case switchedOffInSystemSettings
    /// Icons are drawn from app icons because Screen Recording is off.
    case noScreenRecording

    static func mostSerious(
        isDeniedBySystem: Bool,
        isAccessibilityOff: Bool = false,
        hasSwitchedOffApps: Bool = false,
        hasItemsOutOfReach: Bool,
        isOutOfRoom: Bool,
        isIconNotDrawn: Bool = false,
        hasScreenRecording: Bool
    ) -> LayoutBanner? {
        if isDeniedBySystem { return .deniedBySystem }
        if isAccessibilityOff { return .accessibilityOff }
        if hasItemsOutOfReach { return .outOfReach }
        if isOutOfRoom { return .outOfRoom }
        if isIconNotDrawn { return .iconNotDrawn }
        if hasSwitchedOffApps { return .switchedOffInSystemSettings }
        return hasScreenRecording ? nil : .noScreenRecording
    }

    /// Whether tips may sit beside this warning. A tip under a warning that something is broken is noise.
    static func allowsTips(beside banner: LayoutBanner?) -> Bool {
        banner == nil || banner == .noScreenRecording
    }

    /// The running apps' names, as a localized list, for the warnings that name them.
    @MainActor
    static func appNames(for bundleIDs: Set<String>) -> String {
        let names = bundleIDs.sorted().map { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first?.localizedName ?? bundleID
        }
        return names.formatted(.list(type: .and))
    }

    /// The Visible items macOS is not drawing, in bar order.
    static func itemsNotDrawn(visibleItems: [MenuBarItem], notDrawnTags: Set<MenuBarItemTag>) -> [MenuBarItem] {
        visibleItems.filter { notDrawnTags.contains($0.tag) }
    }

    /// The Visible items in a display's folded set (NativeOverflowPresence), in bar order.
    static func foldedItems(visibleItems: [MenuBarItem], folded: Set<String>) -> [MenuBarItem] {
        visibleItems.filter { folded.contains($0.canonicalIdentifier) }
    }

    /// Their names, each once, as naming gives them.
    static func namesFolded(visibleItems: [MenuBarItem], folded: Set<String>, naming: (MenuBarItem) -> String = { $0.displayName }) -> [String] {
        Array(foldedItems(visibleItems: visibleItems, folded: folded).map(naming).uniqued())
    }

    /// The names of the Visible items macOS is not drawing, in bar order, each name once.
    static func namesNotDrawn(visibleItems: [MenuBarItem], notDrawnTags: Set<MenuBarItemTag>) -> [String] {
        Array(itemsNotDrawn(visibleItems: visibleItems, notDrawnTags: notDrawnTags).map(\.displayName).uniqued())
    }
}
