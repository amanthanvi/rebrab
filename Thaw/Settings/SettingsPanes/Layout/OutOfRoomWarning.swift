//
//  OutOfRoomWarning.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarControlCore
import MenuBarModel
import SwiftUI
import ThawUI

/// The Layout pane's warning while macOS hides items it has no room for on the bar.
struct OutOfRoomWarning: View {
    /// The Visible items macOS is not drawing, or empty when Thaw cannot tell which.
    let hiddenItemNames: [String]
    @Environment(AppState.self) private var appState: AppState?

    var body: some View {
        if Self.isIconFolded(registration: appState?.itemManager.controlRegistration) || Self.isIconAbsent(registration: appState?.itemManager.controlRegistration) {
            MissingIconNotice()
        } else {
            itemsWarning
        }
    }

    /// Whether macOS has folded Rebrab's own icon into its overflow: the last scan found it registered with MenuBarAgent and drawn
    /// left of the chevron (#126). Not for an icon that simply isn't registered yet, which is a different state.
    static func isIconFolded(registration: ControlRegistration?) -> Bool {
        registration == .folded
    }

    /// Whether settling ended without macOS ever showing Rebrab's icon: the bar had no room for a new item, so the items are listed
    /// without it (#126).
    static func isIconAbsent(registration: ControlRegistration?) -> Bool {
        registration == .absent
    }

    /// Whether the last scan found Rebrab's icon registered and in the walk with its frame parked off the bar: macOS isn't drawing
    /// it, and nothing on the bar brings it back (ControlRegistration.parked). Not out of room: its own notice, above the bars.
    static func isIconParked(registration: ControlRegistration?) -> Bool {
        registration == .parked
    }

    /// The cause #193 names in the hiding method's annotation, in the same words: Standard hiding hides anything, and macOS then
    /// hides the icon of every app outside /Applications, Rebrab's own included.
    static let ownIconOutsideApplicationsMessage = LocalizedStringResource(
        "\(Constants.displayName) itself runs from outside /Applications, so macOS hides its icon too while it hides anything. Move \(Constants.displayName) to the Applications folder, or choose Per-app.",
        comment: "Shown while Standard hiding is chosen and Rebrab runs from outside /Applications: macOS then hides Rebrab's own icon whenever Rebrab hides anything"
    )

    static let parkedIconMessage = LocalizedStringResource(
        "macOS isn’t drawing \(Constants.displayName)’s icon right now. Your hidden items are still a hotkey away: set one for “Show or hide hidden items” in Hotkeys. To come back to these settings, open \(Constants.displayName) again.",
        comment: "Layout notice while macOS keeps Rebrab's own icon registered but doesn't draw it, for no cause Rebrab can name"
    )

    /// The parked icon's message: the cause when Rebrab can name it (Standard hiding, and Rebrab outside /Applications), otherwise
    /// what still works without the icon. Whether the notice offers the Hotkeys pane goes with it: not beside a named cause.
    static func parkedIconNotice(standardHiding: Bool, rebrabOutsideApplications: Bool) -> (message: LocalizedStringResource, offersHotkeys: Bool) {
        standardHiding && rebrabOutsideApplications ? (ownIconOutsideApplicationsMessage, false) : (parkedIconMessage, true)
    }

    static let absentIconMessage = LocalizedStringResource(
        "Your menu bar is full, so macOS hasn’t shown the icon yet. Turn off an item in System Settings \(Constants.menuArrow) Menu Bar to make room, and it appears.",
        comment: "Layout warning while Rebrab's own icon was never placed on the menu bar because the menu bar is full"
    )

    static let foldedIconMessage = LocalizedStringResource(
        "The menu bar is full, so macOS has folded the icon into its overflow. \(Constants.displayName) tries to bring it back. If it stays hidden, make room by turning off other items in System Settings \(Constants.menuArrow) Menu Bar, or ⌘-drag the icon to the right of the others.",
        comment: "Layout warning while Rebrab's own icon is folded into macOS's overflow because the menu bar is full"
    )

    @ViewBuilder
    private var itemsWarning: some View {
        let offersMove = Self.offersMove(namedItems: hiddenItemNames, canMove: appState != nil)
        SettingsWarningPill(
            title: "Some items don’t fit in the menu bar",
            message: Self.message(naming: hiddenItemNames),
            systemImage: "exclamationmark.triangle.fill",
            tint: .orange,
            actionTitle: offersMove ? "Move to Hidden" : nil,
            action: offersMove ? {
                if let appState { Self.moveNotDrawnItemsToHidden(appState: appState) }
            } : nil
        )
    }

    /// The button needs items to move: an overflow Thaw can't attribute names nothing.
    static func offersMove(namedItems: [String], canMove: Bool) -> Bool {
        canMove && !namedItems.isEmpty
    }

    /// Moves the Visible items macOS has folded behind its » on the bars' display into Hidden, as the pane's other
    /// hints do: only that display's fresh, keyed matches (NativeOverflowPresence.keyedMatches), never a kept set or a
    /// match by process alone. Before committing, each is checked again on a fresh read: still in Visible, and still
    /// folded under the same key. An item is moved only when that hides it and nothing else (movableToHidden); the first
    /// one left where it is says why in Layout's pill. Returns the task that moves them, if there is one.
    @discardableResult
    static func moveNotDrawnItemsToHidden(
        appState: AppState,
        move: (@MainActor ([MenuBarItem]) -> Void)? = nil
    ) -> Task<Void, Never>? {
        let keyed = appState.nativeOverflowPresence.keyedMatches(on: appState.itemManager.itemDisplayID)
        let gate = appState.menuBarManager.revealGate
        // An item behind a reveal lock is neither named nor moved from here (MB-SEC-056).
        let targets = LayoutBanner.foldedItems(visibleItems: gate.unlockedItems(appState.itemManager.managedItems(for: .visible)), folded: Set(keyed.keys))
        guard !targets.isEmpty else { return nil }
        return Task { @MainActor in
            // Layout's own move: refused first while the saved layout is held (#474).
            guard !LayoutHeldRefusal.refuses(appState) else { return }
            let confirmed = await stillFolded(targets, keyed: keyed, appState: appState)
            guard !confirmed.isEmpty else { return }
            let (movable, refusals) = movableToHidden(
                confirmed,
                record: appState.menuBarManager.sectionController.sectionAssignment,
                live: appState.itemManager.managedItems
            )
            // One pill at a time: the first item left where it is says why.
            if let refusal = refusals.first { appState.layoutFeedback.post(refusal) }
            guard !movable.isEmpty else { return }
            (move ?? { MenuBarSearchItemActions.move($0, to: .hidden, appState: appState) })(movable)
        }
    }

    /// The targets still folded on a fresh off-main read: still in Visible, not behind a reveal lock, and folded under
    /// the same key as in `keyed`. Shared with the notch's "Under the notch" page (NS-SURF-019), which checks its own
    /// rules again in the same main-actor turn, after this returns.
    static func stillFolded(_ targets: [MenuBarItem], keyed: [String: ItemKey], appState: AppState) async -> [MenuBarItem] {
        let gate = appState.menuBarManager.revealGate
        let visible = appState.itemManager.managedItems(for: .visible).filter { !$0.isControlItem }
        let (fresh, _) = await NativeOverflowSignals.freshMatches(among: visible, pid: appState.itemManager.resolvedPID)
        return targets.filter { item in
            appState.menuBarManager.sectionController.section(for: item) == .visible
                && !gate.isScreened(item.uniqueIdentifier)
                && keyed[item.canonicalIdentifier].map { fresh[item.canonicalIdentifier] == .key($0) } == true
        }
    }

    /// Of the confirmed items, those Move to Hidden moves, and why each other one stays (#180):
    /// - one the section controller would drop: it checks the move with the experimental system-item switch off whatever
    ///   the setting (`RebrabSectionController.assignGroup`), so the switch never makes the move silently do nothing;
    /// - one whose move would hide other items of its app, or nothing, since hiding works per app
    ///   (`HidingPlan.concealsAlone`).
    static func movableToHidden(
        _ items: [MenuBarItem],
        record: [String: MenuBarSectionName],
        live: [MenuBarItem],
        canAssign: (MenuBarItem) -> Bool = { MenuBarBackendProvider.current.canAssign($0, to: .hidden, experimentalSystemItemHiding: false) }
    ) -> (movable: [MenuBarItem], refusals: [LayoutBarFeedbackCenter.Refusal]) {
        let liveIdentifiers = Set(live.map(\.canonicalIdentifier))
        var movable: [MenuBarItem] = []
        var refusals: [LayoutBarFeedbackCenter.Refusal] = []
        for item in items {
            if !canAssign(item) {
                refusals.append(LayoutBarFeedbackCenter.spacerRefusal(for: [item], to: .hidden)
                    ?? LayoutBarFeedbackCenter.itemCannotMove(itemName: item.displayName, section: .hidden).naming(items: [item.uniqueIdentifier]))
            } else if !HidingPlan.concealsAlone(item.canonicalIdentifier, record: record, live: liveIdentifiers) {
                let appName = MenuBarItemDisplayName.ownerName(for: item) ?? item.displayName
                refusals.append(LayoutBarFeedbackCenter.hidesWithItsApp(itemName: item.displayName, appName: appName).naming(
                    items: [item.uniqueIdentifier],
                    owners: item.tag.namespace.bundleIdentifier.map { [$0] } ?? [],
                    screenedMessage: LayoutBarFeedbackCenter.hidesWithItsAppScreened
                ))
            } else {
                movable.append(item)
            }
        }
        return (movable, refusals)
    }

    static func message(naming names: [String]) -> LocalizedStringResource {
        guard !names.isEmpty else {
            return "macOS is hiding items it has no room for on this display. Move some items to Hidden to make room."
        }
        let list = names.formatted(.list(type: .and))
        return "macOS is hiding items it has no room for on this display, including \(list). Move some items to Hidden to make room."
    }
}

/// Watches macOS's overflow for the display the bars show, so cache walks do not re-diff the whole pane.
struct OutOfRoomSync: ViewModifier {
    let itemManager: MenuBarItemManager
    let presence: NativeOverflowPresence
    /// Screens the names by its reveal gate, and names a folder icon as its folder is shown now (MB-SEC-056).
    let appState: AppState
    let sync: (Bool, [String]) -> Void

    func body(content: Content) -> some View {
        // A folded Rebrab icon is out of room too, and the native overflow the engine reports may be unknown (#126).
        let isIconFolded = OutOfRoomWarning.isIconFolded(registration: itemManager.controlRegistration) || OutOfRoomWarning.isIconAbsent(registration: itemManager.controlRegistration)
        let isOutOfRoom = presence.isPresent(on: itemManager.itemDisplayID) || isIconFolded
        // Fresh, keyed matches only: never a kept set or a match by process alone.
        let folded = Set(presence.keyedMatches(on: itemManager.itemDisplayID).keys)
        content.onChange(of: isOutOfRoom, initial: true) {
            report(isOutOfRoom, folded: folded)
        }
        .onChange(of: folded) {
            report(isOutOfRoom, folded: folded)
        }
        // A relock or a move behind a lock changes which names may show (06#1).
        .onChange(of: appState.menuBarManager.revealGate.screeningRevision) {
            report(isOutOfRoom, folded: folded)
        }
    }

    /// The names are of that display's fresh, keyed matches alone (NativeOverflowPresence.keyedMatches).
    private func report(_ isOutOfRoom: Bool, folded: Set<String>) {
        sync(isOutOfRoom, Self.names(isOutOfRoom, visibleItems: itemManager.managedItems(for: .visible), folded: folded, appState: appState))
    }

    /// The folded Visible items the warning names, without any behind a reveal lock, and a folder icon by the name its
    /// folder shows now, which leaves out a member behind a lock (MB-SEC-056).
    static func names(_ isOutOfRoom: Bool, visibleItems: [MenuBarItem], folded: Set<String>, appState: AppState) -> [String] {
        guard isOutOfRoom else { return [] }
        let gate = appState.menuBarManager.revealGate
        return LayoutBanner.namesFolded(visibleItems: gate.unlockedItems(visibleItems), folded: folded) {
            GroupFolders.shownName(of: $0, appState: appState) ?? $0.displayName
        }
    }
}

/// The warning for an icon that macOS has folded away, never placed (#126) or keeps undrawn, where the user lands: Layout, and
/// Simple Mode's page.
struct MissingIconNotice: View {
    @Environment(AppState.self) private var appState: AppState?

    var body: some View {
        let registration = appState?.itemManager.controlRegistration
        if OutOfRoomWarning.isIconParked(registration: registration), let appState {
            let notice = OutOfRoomWarning.parkedIconNotice(
                standardHiding: HidingMethod(nativeAppHidingEnabled: appState.settings.layout.enableNativeAppHiding) == .standard,
                rebrabOutsideApplications: OutsideApplications.isRebrabAffected(bundlePath: Bundle.main.bundlePath)
            )
            // Simple Mode's page has the hotkey's own row and no Hotkeys pane to open.
            let offersHotkeys = notice.offersHotkeys && !appState.settings.general.simpleMode
            SettingsWarningPill(
                title: "\(Constants.displayName)’s icon isn’t showing",
                message: notice.message,
                systemImage: "eye.slash",
                tint: .orange,
                actionTitle: offersHotkeys ? "Open Hotkeys" : nil,
                action: offersHotkeys ? { appState.navigationState.settingsNavigationIdentifier = .hotkeys } : nil
            )
        } else if OutOfRoomWarning.isIconFolded(registration: registration) {
            SettingsWarningPill(
                title: "\(Constants.displayName)’s icon is hidden by macOS",
                message: OutOfRoomWarning.foldedIconMessage,
                systemImage: "exclamationmark.triangle.fill",
                tint: .orange,
                actionTitle: "Open Menu Bar Settings",
                action: { Constants.openMenuBarSystemSettings() }
            )
        } else if OutOfRoomWarning.isIconAbsent(registration: registration) {
            SettingsWarningPill(
                title: "\(Constants.displayName)’s icon isn’t on the menu bar",
                message: OutOfRoomWarning.absentIconMessage,
                systemImage: "exclamationmark.triangle.fill",
                tint: .orange,
                actionTitle: "Open Menu Bar Settings",
                action: { Constants.openMenuBarSystemSettings() }
            )
        }
    }
}
