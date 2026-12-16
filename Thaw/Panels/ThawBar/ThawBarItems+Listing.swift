//
//  ThawBarItems+Listing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// The Rebrab Bar's listing in two parts (MB-SB-011). Kept out of ThawBarItems.swift, whose type is at its SwiftLint length.
extension ThawBarItems {
    /// The live Rebrab Bar's listing, from the app state it draws for: its menu bar manager (what is switched off, what a stand-in
    /// replaces, the lock), its presence, and **its own settings, where the display's contents choice is read**.
    static func items(
        in section: MenuBarSection.Name,
        folderMembers: [String]? = nil,
        itemManager: MenuBarItemManager,
        appState: AppState,
        on displayID: CGDirectDisplayID? = nil
    ) -> ThawBarListing {
        items(
            in: section,
            folderMembers: folderMembers,
            itemManager: itemManager,
            menuBarManager: appState.menuBarManager,
            presence: appState.nativeOverflowPresence,
            on: displayID,
            displaySettings: appState.settings.displaySettings
        )
    }

    /// The listing for the live app: what is switched off and what a stand-in replaces come from menuBarManager, the
    /// Visible items macOS has folded come from the presence (menuBarManager's app's unless given), for displayID's bar alone,
    /// and, for a Hidden bar whose display's Bar is on and says Hidden and Visible, the Visible part (MB-SB-011).
    /// `contents` is the choice already made for displayID (the Displays preview's, which may speak for the template or a
    /// display that isn't connected); nil reads the display's own from `displaySettings` (the app's unless given), which is
    /// Hidden only while its Bar is off. `screens` is the
    /// displays' bounds the Visible part's drawn-on-a-bar test reads; nil reads the live displays, and a test gives its own.
    static func items(
        in section: MenuBarSection.Name,
        folderMembers: [String]? = nil,
        itemManager: MenuBarItemManager,
        menuBarManager: MenuBarManager,
        presence: NativeOverflowPresence? = nil,
        on displayID: CGDirectDisplayID? = nil,
        contents: ThawBarContents? = nil,
        screens: [CGRect]? = nil,
        displaySettings: DisplaySettingsManager? = nil,
        isSettingsProcess: Bool = SettingsProcessApp.isRequested,
        presentationID: UUID? = nil
    ) -> ThawBarListing {
        // A locked section lists nothing, and a folder leaves out its members in one (MB-SEC-056). Locked is as the
        // preview host presentationID sees it; the Rebrab Bar itself passes none, the global answer (06#8).
        let gate = menuBarManager.revealGate
        guard folderMembers != nil || gate.lockedSections(revealing: section, for: presentationID).isEmpty else { return .empty }
        let presence = presence ?? menuBarManager.appState?.nativeOverflowPresence
        let listing = listing(
            in: section,
            folderMembers: folderMembers,
            itemManager: itemManager,
            switchedOff: menuBarManager.nativeAppHidingExperiment.userSwitchedOffBundleIDs,
            replacedOriginals: menuBarManager.systemExtraTakeover.replacedOriginalIdentifiers,
            overflowConcealed: (presence?.folded(on: displayID) ?? []).union(itemManager.automaticOverflowIdentifiers(on: displayID)),
            visiblePart: visiblePartInputs(
                section: section,
                folderMembers: folderMembers,
                contents: contents ?? contentsChosen(for: displayID, settings: displaySettings ?? menuBarManager.appState?.settings.displaySettings),
                itemManager: itemManager,
                menuBarManager: menuBarManager,
                presence: presence,
                on: displayID,
                screens: screens,
                isSettingsProcess: isSettingsProcess
            )
        )
        return ThawBarListing(
            hidden: listing.hidden.filter { !gate.isScreened($0.uniqueIdentifier, for: presentationID) },
            visible: listing.visible.filter { !gate.isScreened($0.uniqueIdentifier, for: presentationID) }
        )
    }

    /// The contents a display's Bar lists: its own choice while its Bar is on, and Hidden only otherwise.
    static func contentsChosen(for displayID: CGDirectDisplayID?, settings: DisplaySettingsManager?) -> ThawBarContents {
        guard let displayID, let settings else { return .hidden }
        let configuration = settings.configuration(for: displayID)
        return ThawBarContents.effective(configuration.thawBarContents, useThawBar: configuration.useThawBar)
    }

    /// The Visible part's inputs, or nil when the bar lists none: not a Hidden bar, a folder, Hidden-only contents, or a fold
    /// listing that can't be trusted yet (`ThawBarVisiblePart.isWithheld`).
    private static func visiblePartInputs(
        section: MenuBarSection.Name,
        folderMembers: [String]?,
        contents: ThawBarContents,
        itemManager: MenuBarItemManager,
        menuBarManager: MenuBarManager,
        presence: NativeOverflowPresence?,
        on displayID: CGDirectDisplayID?,
        screens: [CGRect]?,
        isSettingsProcess: Bool
    ) -> ThawBarVisiblePart.Inputs? {
        guard section == .hidden, folderMembers == nil, contents == .hiddenAndVisible,
              !ThawBarVisiblePart.isWithheld(
                  presence: presence, on: displayID, cache: itemManager.itemDisplayID, isSettingsProcess: isSettingsProcess
              )
        else { return nil }
        // As isFoldedTile reads it: ConcealedPress, the tests' override, exists only in Debug.
        let folded: Set<String>
        #if DEBUG
        folded = ConcealedPress.folded ?? presence?.allFolded ?? []
        #else
        folded = presence?.allFolded ?? []
        #endif
        return ThawBarVisiblePart.Inputs(
            concealed: menuBarManager.sectionController.effectivelyConcealedIdentifiers,
            folded: folded,
            notShown: itemManager.itemsNotShownOnBarTags,
            overflowBounds: overflowControlBounds(presence: presence, barDisplay: displayID, cacheDisplay: itemManager.itemDisplayID),
            screens: screens ?? BarAxis.liveDisplayBounds(),
            folderNames: currentFolderNames(in: menuBarManager.appState)
        )
    }

    /// Folder icons are presentations owned by the app. An old UUID-shaped title in the cache
    /// is not sufficient to include a tile after its group or folder has gone away.
    static func currentFolderNames(in appState: AppState?) -> Set<String> {
        guard let appState else { return [] }
        let ids = appState.groupFolders.folderIDs
        return Set(appState.itemGroupManager.groupSet.groups.compactMap { group in
            ids.contains(group.id) ? GroupFolders.autosaveName(for: group.id) : nil
        })
    }

    /// The frames of macOS's overflow controls, in one global coordinate space: every display's the engine has answered for, and
    /// the probe's own for the Bar's display and for the display the item cache describes. An item's frame comes from the cache,
    /// whichever display the Bar opens on, so its frame is compared with the controls of every display, not the Bar's alone.
    static func overflowControlBounds(
        presence: NativeOverflowPresence?,
        barDisplay: CGDirectDisplayID?,
        cacheDisplay: CGDirectDisplayID?,
        probe: (CGDirectDisplayID) -> [CGRect] = { MenuBarItemAXProvider.nativeOverflowControlBounds(on: $0) }
    ) -> [CGRect] {
        let engine = presence?.answers.values.flatMap(\.controls) ?? []
        let probed = Set([barDisplay, cacheDisplay].compactMap { $0 }).flatMap(probe)
        return engine + probed
    }

    /// Whether message is Hidden's plain "Nothing in Hidden yet.", which says no more than that the bar has nothing to list.
    static func isPlainEmptyMessage(_ message: LocalizedStringResource) -> Bool {
        String(localized: message) == String(localized: "Nothing in Hidden yet.")
    }

    /// `items` as the two parts the bar draws: Hidden's, which is today's list, and the Visible part when `visiblePart` is given
    /// (MB-SB-011), for a Hidden bar only. The Visible part leaves out whatever the Hidden part lists (the folded items it
    /// appends, `overflowConcealed`), so no item is listed twice, and takes the same switched-off and replaced filters.
    static func listing(
        in section: MenuBarSection.Name,
        folderMembers: [String]? = nil,
        itemManager: MenuBarItemManager,
        switchedOff: Set<String>,
        replacedOriginals: Set<String>,
        overflowConcealed: Set<String> = [],
        allowsAlwaysHidden: Bool? = nil,
        visiblePart: ThawBarVisiblePart.Inputs? = nil
    ) -> ThawBarListing {
        // A folder's members come from `managedItems`, the published cache itself, so they need no other filter.
        if let folderMembers {
            let members = folderMembers.compactMap { identifier in
                itemManager.managedItems.first {
                    $0.canonicalIdentifier == identifier
                }
            }
            return ThawBarListing(hidden: ReplacedOriginals.excluding(members, replaced: replacedOriginals), visible: [])
        }
        let listing = itemManager.publishedListing(allowsAlwaysHidden: allowsAlwaysHidden)
        var sectionItems = listing[section]
        if section == .hidden, !overflowConcealed.isEmpty {
            sectionItems += listing[.visible].filter { ItemConcealment.isConcealed($0.uniqueIdentifier, in: overflowConcealed) }
        }
        func filtered(_ items: [MenuBarItem]) -> [MenuBarItem] {
            ReplacedOriginals.excluding(UserSwitchedOffApps.excluding(items, switchedOff: switchedOff), replaced: replacedOriginals)
        }
        var visibleItems: [MenuBarItem] = []
        if section == .hidden, var inputs = visiblePart {
            inputs.folded.formUnion(overflowConcealed)
            visibleItems = filtered(ThawBarVisiblePart.items(from: listing[.visible], inputs: inputs))
        }
        return ThawBarListing(hidden: filtered(sectionItems), visible: visibleItems)
    }
}

extension ThawBarItems {
    /// A Bar tile can be one of Rebrab's own folder buttons. Resolve the current
    /// group again before presenting it. A stale icon must never open a replacement item.
    static func openFolder(_ item: MenuBarItem, appState: AppState, on screen: NSScreen) -> Bool {
        guard let id = GroupFolders.folderID(of: item.tag),
              appState.groupFolders.isFolder(.user(id)),
              let group = appState.itemGroupManager.groupSet.group(id: id),
              !appState.menuBarManager.revealGate.isScreened(item.uniqueIdentifier)
        else { return false }
        let panel = appState.menuBarManager.thawBarPanel
        return panel.show(
            section: .hidden,
            on: screen,
            triggeredByHotkey: panel.acceptsKeyboard ? .section : nil,
            presentation: .folder,
            folderMembers: group.memberIdentifiers
        )
    }

    static func folderImage(for item: MenuBarItem, appState: AppState) -> NSImage? {
        guard let id = GroupFolders.folderID(of: item.tag),
              appState.groupFolders.isFolder(.user(id)),
              appState.itemGroupManager.groupSet.group(id: id) != nil
        else { return nil }
        let folders = appState.groupFolders
        return GroupFolders.iconImage(for: folders.style(for: id), in: folders.iconDirectory)
    }

    /// A concealed spacer has no live window to capture. Use its descriptor in both the Bar
    /// and the preview, including a blank spacer whose transparent image is intentional.
    static func spacerImage(for item: MenuBarItem, appState: AppState) -> NSImage? {
        guard item.tag.isThawOwnedNamespace, MenuBarSpacerManager.isSpacerTag(item.tag),
              let spacer = appState.spacerManager.spacer(for: item) ?? MenuBarSpacerIdentity.storedSpacer(for: item.tag)
        else { return nil }
        return MenuBarSpacerManager.spacerImage(for: spacer)
    }
}
