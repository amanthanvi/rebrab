//
//  ThawBarItems.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// The items a Thaw Bar shows, shared by the bar and its Settings preview so the two can't drift.
@MainActor
enum ThawBarItems {
    /// What an empty bar says. While macOS's overflow shows and its folded items can't be listed, Hidden doesn't claim
    /// to be empty (M2 S3). `membersAbsent` is `allMembersAbsent` (#282), `membersUnseen` is `noMemberPublished` (#69).
    static func emptyMessage(
        for section: MenuBarSection.Name,
        presence: NativeOverflowPresence?,
        on displayID: CGDirectDisplayID,
        membersAbsent: Bool = false,
        membersUnseen: Bool = false
    ) -> LocalizedStringResource {
        emptyMessage(
            for: section,
            listingUnknown: presence?.isListingUnknown(on: displayID) == true,
            unnamedFolds: presence?.hasUnnamedFolds(on: displayID) == true,
            membersAbsent: membersAbsent,
            membersUnseen: membersUnseen
        )
    }

    /// The message for the live app's empty section: `membersAbsent` and `membersUnseen` are the functions of those names.
    static func emptyMessage(
        for section: MenuBarSection.Name,
        folderMembers: [String]?,
        itemManager: MenuBarItemManager,
        menuBarManager: MenuBarManager,
        on displayID: CGDirectDisplayID
    ) -> LocalizedStringResource {
        let allowsAlwaysHidden = menuBarManager.appState?.settings.layout.enableAlwaysHiddenSection ?? false
        return emptyMessage(
            for: section,
            presence: menuBarManager.appState?.nativeOverflowPresence,
            on: displayID,
            membersAbsent: membersAbsent(
                in: section,
                folderMembers: folderMembers,
                itemManager: itemManager,
                controller: menuBarManager.sectionController,
                allowsAlwaysHidden: allowsAlwaysHidden
            ),
            membersUnseen: membersUnseen(
                in: section,
                folderMembers: folderMembers,
                itemManager: itemManager,
                controller: menuBarManager.sectionController,
                allowsAlwaysHidden: allowsAlwaysHidden
            )
        )
    }

    /// Per section. Always Hidden never looks at the overflow flags (they are about Visible items macOS folded, which Hidden
    /// lists); Hidden says it can't read, then points at macOS's » menu, and only then speaks of its members. Of those, that
    /// their apps aren't running is the narrower claim and comes first; then that Rebrab hasn't seen them (#69).
    static func emptyMessage(
        for section: MenuBarSection.Name,
        listingUnknown: Bool,
        unnamedFolds: Bool = false,
        membersAbsent: Bool = false,
        membersUnseen: Bool = false
    ) -> LocalizedStringResource {
        if section == .alwaysHidden {
            if membersAbsent { return "The apps in Always Hidden aren't running." }
            if membersUnseen { return "Always Hidden's items show here once Rebrab has seen them in the menu bar." }
            return "Nothing in Always Hidden yet."
        }
        if listingUnknown { return "Can't read the menu bar right now." }
        if unnamedFolds { return "Open the items that don't fit from macOS's » menu." }
        if membersAbsent { return "The apps in Hidden aren't running." }
        if membersUnseen { return "Hidden's items show here once Rebrab has seen them in the menu bar." }
        return "Nothing in Hidden yet."
    }

    /// Whether an empty section's record has members whose apps aren't running, so the bar can say so (#282). True only when
    /// the claim is true:
    /// - **(a)** publication has published something (before the first pass the cache is empty and nothing is known);
    /// - **(b)** the section's recorded members aren't empty, Always Hidden's counted in Hidden while Always Hidden is off,
    ///   as `rebucket` does;
    /// - **(c)** every one is an app's key: not a host's or Rebrab's own (`isSystemItem`, `ownBundleIDs`) and not a UUID or null
    ///   namespace;
    /// - **(d)** none is in the published cache;
    /// - **(e)** the controller's latest pass read exists and lists no process of any member's app (the namespace the walk
    ///   files its items under, `RunningApplicationSnapshot.namespacesByPID`). It adds no read of its own.
    ///
    /// A member failing (c), or no read yet, means no claim: the plain message shows.
    static func allMembersAbsent(
        in section: MenuBarSection.Name,
        assignment: [String: MenuBarSectionName],
        allowsAlwaysHidden: Bool,
        published: Set<String>,
        running: RunningApplicationSnapshot?,
        ownBundleIDs: Set<String>
    ) -> Bool {
        guard !published.isEmpty, let running else { return false }
        let members = recordedMembers(in: section, assignment: assignment, allowsAlwaysHidden: allowsAlwaysHidden)
        guard !members.isEmpty else { return false }
        let runningNamespaces = Set(running.namespacesByPID.values)
        for member in members {
            guard !published.contains(MenuBarItemTag.canonicalPersistentIdentifier(member)),
                  let namespace = MenuBarItemTag.persistentIdentifierParts(member)?.namespace,
                  !namespace.isEmpty, namespace != "null", UUID(uuidString: namespace) == nil,
                  !ownBundleIDs.contains(namespace),
                  !MenuBarItemTag(namespace: .string(namespace), title: member).isSystemItem,
                  !runningNamespaces.contains(.string(namespace))
            else { return false }
        }
        return true
    }

    /// Whether an empty section's record has members and publication published none of them, so the bar can say they show
    /// once Rebrab has seen them (#69). Rebrab can't list an item it has never seen in the menu bar: an app launched while
    /// Standard hides it registers its item with no Accessibility extras menu bar (#231), so no walk lists it, and nothing of
    /// it was kept (`AlwaysHiddenPanelListingTests.neverSeenItemHasNothingToList`). The members are counted as in
    /// `allMembersAbsent` (b), and a key of any kind counts. `allMembersAbsent` is the narrower claim, and its message wins.
    static func noMemberPublished(
        in section: MenuBarSection.Name,
        assignment: [String: MenuBarSectionName],
        allowsAlwaysHidden: Bool,
        published: Set<String>
    ) -> Bool {
        let members = recordedMembers(in: section, assignment: assignment, allowsAlwaysHidden: allowsAlwaysHidden)
        return !members.isEmpty && !members.contains { published.contains(MenuBarItemTag.canonicalPersistentIdentifier($0)) }
    }

    /// The section's recorded members, Always Hidden's counted in Hidden while Always Hidden is off, as `rebucket` does.
    private static func recordedMembers(
        in section: MenuBarSection.Name,
        assignment: [String: MenuBarSectionName],
        allowsAlwaysHidden: Bool
    ) -> [String] {
        assignment.filter { _, assigned in
            (assigned == .alwaysHidden && !allowsAlwaysHidden ? MenuBarSectionName.hidden : assigned) == section
        }.map(\.key)
    }

    /// `allMembersAbsent` for the live app, or false for a folder (a folder never claims), a controller that isn't Rebrab's or
    /// a section other than Hidden and Always Hidden.
    static func membersAbsent(
        in section: MenuBarSection.Name,
        folderMembers: [String]?,
        itemManager: MenuBarItemManager,
        controller: any MenuBarSectionControlling,
        allowsAlwaysHidden: Bool
    ) -> Bool {
        guard let controller = claimant(controller, in: section, folderMembers: folderMembers) else { return false }
        return allMembersAbsent(
            in: section,
            assignment: controller.sectionAssignment,
            allowsAlwaysHidden: allowsAlwaysHidden,
            published: itemManager.itemCache.publishedIdentifiers,
            running: controller.ownerlessInputs.running,
            ownBundleIDs: controller.ownBundleIDs
        )
    }

    /// `noMemberPublished` for the live app, or false where `membersAbsent` is.
    static func membersUnseen(
        in section: MenuBarSection.Name,
        folderMembers: [String]?,
        itemManager: MenuBarItemManager,
        controller: any MenuBarSectionControlling,
        allowsAlwaysHidden: Bool
    ) -> Bool {
        guard let controller = claimant(controller, in: section, folderMembers: folderMembers) else { return false }
        return noMemberPublished(
            in: section,
            assignment: controller.sectionAssignment,
            allowsAlwaysHidden: allowsAlwaysHidden,
            published: itemManager.itemCache.publishedIdentifiers
        )
    }

    /// The controller whose record an empty section speaks of: none for a folder, the Visible section or a controller that
    /// isn't Rebrab's.
    private static func claimant(
        _ controller: any MenuBarSectionControlling,
        in section: MenuBarSection.Name,
        folderMembers: [String]?
    ) -> RebrabSectionController? {
        guard folderMembers == nil, section != .visible else { return nil }
        return controller as? RebrabSectionController
    }

    /// A folder's members when one is open, otherwise the section's items without the apps you switched off.
    /// Either way without Apple's items in replacedOriginals, which a stand-in is shown for. Hidden also lists the
    /// Visible items macOS has folded behind its » (overflowConcealed: NativeOverflowPresence, M2 S3), after its own,
    /// so they can be reached while macOS holds them. Both come from one layoutListing() (#86's projection onto the
    /// current membership, so an authored move shows before the next scan), the Visible slice filtered without another
    /// sort. Only items still in Visible are listed.
    ///
    /// **Only what publication published (#277, #282).** The record decides each item's section and order (#69, #76, #86), and
    /// publication decides which items are listed: `publishedListing` keeps the listing to items whose canonical identifier the
    /// published `itemCache` holds, the "present" test `RebrabMenuBarBackend.rebucket` uses, and Layout and Search read the same
    /// function. A retained snapshot outlives its app: publication drops the cache's copy once the app quits, but the retained
    /// store keeps it, and every `layoutListing()` adds it back. The A–Z sort and a profile capture keep it so a closed app
    /// keeps its slot; no list does. They update with `itemCache`, which they observe. `allowsAlwaysHidden` is the
    /// configuration's unless given.
    static func items(
        in section: MenuBarSection.Name,
        folderMembers: [String]? = nil,
        itemManager: MenuBarItemManager,
        switchedOff: Set<String>,
        replacedOriginals: Set<String>,
        overflowConcealed: Set<String> = [],
        allowsAlwaysHidden: Bool? = nil
    ) -> [MenuBarItem] {
        listing(
            in: section,
            folderMembers: folderMembers,
            itemManager: itemManager,
            switchedOff: switchedOff,
            replacedOriginals: replacedOriginals,
            overflowConcealed: overflowConcealed,
            allowsAlwaysHidden: allowsAlwaysHidden
        ).all
    }
}
