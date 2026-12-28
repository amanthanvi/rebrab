//
//  MenuBarSection.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

@MainActor
final class MenuBarSection {
    typealias Name = MenuBarSectionName

    let name: Name

    let controlItem: ControlItem

    weak var appState: AppState?

    /// Engine-facing settings; see MenuBarEngineConfiguration for the dependency boundary.
    private var configuration: any MenuBarEngineConfiguration = AppSettings.engineDefaults

    nonisolated let diagLog = DiagLog(category: "MenuBarSection")

    /// The gap that macOS leaves to the left and right of the notch (in points).
    static nonisolated let notchGap = MenuBarCapacitySnapshot.notchGap

    /// What an inline reveal needs from the front app's menus.
    nonisolated enum PresentationMode: Equatable {
        /// Show the items inline without modifying the application menus.
        case inline
        /// Show the items inline, but only after hiding the application menus.
        case inlineHidingApplicationMenus
    }

    /// Hiding the menus takes the focus from the front app, so it has to free room. Beside a notch it often frees none:
    /// macOS keeps status items right of the notch, and folds what doesn't fit there behind ».
    static nonisolated func presentationMode(
        totalItemsWidth: CGFloat,
        capacity: MenuBarCapacitySnapshot,
        allowHidingApplicationMenus: Bool
    ) -> PresentationMode {
        let besideMenus = capacity.availableWidth(applicationMenus: .visible)
        if let besideMenus, totalItemsWidth <= besideMenus {
            return .inline
        }
        guard allowHidingApplicationMenus else {
            return .inline
        }
        guard let besideMenus, let withoutMenus = capacity.availableWidth(applicationMenus: .hidden) else {
            return .inlineHidingApplicationMenus
        }
        return withoutMenus > besideMenus ? .inlineHidingApplicationMenus : .inline
    }

    private func totalItemsWidthToShow() -> CGFloat {
        guard let appState else { return 0 }

        let hiddenItems = appState.itemManager.itemCache[Name.hidden]
        let visibleItems = appState.itemManager.itemCache[Name.visible]
            .filter { $0.tag != .controlCenter }
        let hiddenWidth = hiddenItems.reduce(0) { acc, item in acc + item.bounds.width }
        let visibleWidth = visibleItems.reduce(0) { acc, item in acc + item.bounds.width }

        switch name {
        case .visible, .hidden:
            return hiddenWidth + visibleWidth
        case .alwaysHidden:
            let alwaysHiddenItems = appState.itemManager.itemCache[Name.alwaysHidden]
            let alwaysHiddenWidth = alwaysHiddenItems.reduce(0) { acc, item in acc + item.bounds.width }
            return alwaysHiddenWidth + hiddenWidth + visibleWidth
        }
    }

    func presentationMode(on screen: NSScreen) -> PresentationMode {
        guard let appState else { return .inline }
        let roomCause: RevealOrigin = (appState.menuBarManager.sectionController as? RebrabSectionController)?.revealOrigin == .user ? .request : .automatic
        // Cached geometry only: ApplicationMenuHider's delayed check asks this on the main actor (M2 S3).
        let capacity = MenuBarCapacitySnapshot.forReveal(on: screen, appState: appState)
        return Self.presentationMode(
            // Room counts only while the reveal in force is the user's own (RebrabSectionController+RevealRoom).
            totalItemsWidth: max(0, totalItemsWidthToShow() - roomFreedWidth(on: screen.displayID, forcingInline: false, cause: roomCause)),
            capacity: capacity,
            allowHidingApplicationMenus: configuration.hideApplicationMenus
        )
    }

    weak var menuBarManager: MenuBarManager? {
        appState?.menuBarManager
    }

    /// Use the active menu bar's screen so icon clicks activate their popups.
    weak var screenForThawBar: NSScreen? {
        NSScreen.activeMenuBarScreenOrMain
    }

    /// The hiding state the user desires for the section.
    var desiredState: ControlItem.HidingState = .hideSection

    var isHidden: Bool {
        // An open Thaw Bar counts as revealed even while the assertion conceals its items.
        // A second click must close it, not rerun prewarm and flash hidden items.
        !isPresentedInBar && (menuBarManager?.sectionController.isSectionHidden(name) ?? true)
    }

    /// The display setting owns Hidden's visibility while Always Hidden stays toggleable.
    var isToggleEnabled: Bool {
        isEnabled && (name != .hidden || menuBarManager?.shouldAlwaysShowHiddenItems != true)
    }

    /// Visible and Hidden stay enabled even with zero-width controls because layout bars drive assignments.
    /// Always Hidden requires user opt-in.
    var isEnabled: Bool {
        switch name {
        case .visible, .hidden:
            true
        case .alwaysHidden:
            configuration.isAlwaysHiddenSectionEnabled
        }
    }

    var hotkey: Hotkey? {
        guard let hotkeys = appState?.settings.hotkeys else {
            return nil
        }
        return switch name {
        case .visible: nil
        case .hidden: hotkeys.hotkey(withAction: .toggleHiddenSection)
        case .alwaysHidden: hotkeys.hotkey(withAction: .toggleAlwaysHiddenSection)
        }
    }

    init(name: Name, controlItem: ControlItem) {
        self.name = name
        self.controlItem = controlItem
    }

    convenience init(name: Name) {
        let controlItem = switch name {
        case .visible:
            ControlItem(identifier: .visible)
        case .hidden:
            ControlItem(identifier: .hidden)
        case .alwaysHidden:
            ControlItem(identifier: .alwaysHidden)
        }
        self.init(name: name, controlItem: controlItem)
    }

    func performSetup(with appState: AppState, displays: DisplayEnvironment) {
        self.appState = appState
        configuration = appState.settings
        controlItem.performSetup(with: appState, displayInvalidations: displays.invalidations)
        desiredState = controlItem.state
    }

    /// Flush appearance synchronously after assertion swaps; deferred divider width changes cause two animated reflows.
    /// - Parameter screen: Screen to update for; nil selects the best screen automatically.
    func updateControlItemState(for screen: NSScreen? = nil) {
        guard let appState else { return }

        if desiredState == .showSection {
            controlItem.state = .showSection
            controlItem.applyAppearanceNow()
            return
        }

        // Prefer the active menu bar so pointer movement does not change visibility.
        guard let activeScreen = NSScreen.screenWithActiveMenuBar ?? screen ?? NSScreen.main else {
            controlItem.state = desiredState
            controlItem.applyAppearanceNow()
            return
        }

        let displaySettings = appState.settings.displaySettings
        let useThawBar = appState.menuBarManager.shouldUseThawBar(for: activeScreen.displayID, section: name, forAlwaysShow: true)
        let alwaysShow = !appState.menuBarManager.isZenModeActive
            && displaySettings.alwaysShowHiddenItems(for: activeScreen.displayID)

        if name != .alwaysHidden, alwaysShow, !useThawBar {
            controlItem.state = .showSection
        } else {
            controlItem.state = desiredState
        }
        controlItem.applyAppearanceNow()
    }

    /// Capture glyphs while the section is revealed to replace app-icon fallbacks in layout and search.
    private func refreshRevealedItemImages() {
        guard let appState else { return }
        let revealedName = name == .alwaysHidden ? Name.alwaysHidden : Name.hidden
        let sections: [Name] = revealedName == .alwaysHidden ? Name.allCases : [.visible, .hidden]

        Task { @MainActor [weak appState] in
            // Wait for revealed AX elements before capture.
            // Skip boundary repair: preferred-position writes invalidate Thaw's hit target.
            try? await Task.sleep(for: .milliseconds(500))
            guard
                let appState,
                !Task.isCancelled,
                appState.menuBarManager.sectionController.revealedSection == revealedName
            else {
                return
            }

            await appState.itemManager.cacheItemsRegardless(
                skipRecentMoveCheck: true,
                resolveSourcePID: false,
                skipSavedLayoutApply: true
            )

            guard appState.menuBarManager.sectionController.revealedSection == revealedName else { return }
            await appState.imageCache.recaptureNow(sections: sections)
        }
    }

    func hide(using manager: MenuBarManager? = nil, ownSwapHide: RevealGate.OwnSwapHideToken? = nil) {
        guard let menuBarManager = manager ?? menuBarManager else {
            return
        }

        menuBarManager.rehideController?.hidden(name, closingPresentation: !isHidden)
        menuBarManager.revealGate.relock(ownSwapHide: ownSwapHide)
        if !isHidden {
            if menuBarManager.shouldAlwaysShowHiddenItems {
                menuBarManager.synchronizeAlwaysShowHiddenItems(closingSections: true)
            } else {
                menuBarManager.sectionController.hideRevealedSections()
            }
            menuBarManager.thawBarPanelIfCreated?.close(ownSwapHide: ownSwapHide)
        }
        resetClosedPresentationState(using: menuBarManager)
    }

    private func resetClosedPresentationState(using menuBarManager: MenuBarManager) {
        menuBarManager.showOnHoverAllowed = !menuBarManager.isZenModeActive
        for section in menuBarManager.sections {
            section.desiredState = .hideSection
            section.updateControlItemState(for: nil)
        }
    }
}

extension MenuBarSection {
    /// True while the section controller can't hide items, which is always the
    /// case until Rebrab's own controller lands (ADR 0014). Nothing is concealed
    /// then, so show() returns at once rather than open an empty bar and start
    /// a rehide timer. hide() still runs, so a bar opened elsewhere, such as
    /// from Settings, can be closed.
    var isRevealUnavailable: Bool {
        menuBarManager?.sectionController.isHidingAvailable == false
    }
}

// Kept out of the class body, which the lint baseline holds at its size.
extension MenuBarSection {
    /// Shows on eventScreen (or active display). User reveals own state over capture prewarm; hover marks reveal after return.
    func show(triggeredByHotkey shortcut: SectionShortcut? = nil, forcingInline: Bool = false, on eventScreen: NSScreen? = nil, origin: RevealOrigin = .automatic, onResolved: (@MainActor (Bool) -> Void)? = nil) {
        if standsDownForZen(origin) { onResolved?(false); return } // a gesture during Zen reveals nothing (MB-REV-016)
        menuBarManager?.noteUserRevealOwnership()
        appState?.hidEventManager.isHoverReveal = false
        let wasPresented = isPresented(for: shortcut)
        let enabled = shortcut == .barAtPointer ? isToggleEnabled : isEnabled
        guard let menuBarManager, enabled, !isRevealUnavailable,
              Self.shouldReveal(isHidden: !wasPresented, forcingInline: forcingInline, isHiddenInline: menuBarManager.sectionController.isSectionHidden(name))
        else {
            if shortcut != .barAtPointer {
                takeOverHeldReveal(origin, triggeredByHotkey: shortcut, on: eventScreen)
            }
            if name == .alwaysHidden { diagLog.debug("show(alwaysHidden) aborted: menuBarManager=\(self.menuBarManager != nil), isEnabled=\(isEnabled), isHidden=\(isHidden)") }
            onResolved?(false)
            return
        }
        guard passesRevealLock(origin, triggeredByHotkey: shortcut, forcingInline: forcingInline, on: eventScreen, onResolved: onResolved) else { return }
        defer { onResolved?(isPresented(for: shortcut) != wasPresented) }

        menuBarManager.rehideController?.revealed()

        if shortcut == .barAtPointer {
            // Resolve the pointer's display after any unlock dialog. Never fall back to an inline reveal.
            guard let screen = NSScreen.screenWithMouseOrMain else { return menuBarManager.thawBarPanel.refuseOpening(of: name) }
            return presentInRebrabBar(on: screen, triggeredByHotkey: shortcut, in: menuBarManager)
        }

        // ThawBarPanel captures glyphs during a brief reveal and forwards clicks through revealClickAndConceal.
        let revealScreen = eventScreen ?? screenForThawBar
        if !forcingInline, let screen = revealScreen, opensInRebrabBar(on: screen.displayID) {
            return presentInRebrabBar(on: screen, triggeredByHotkey: shortcut, in: menuBarManager)
        }

        presentInline(on: revealScreen, origin: origin, forcingInline: forcingInline, in: menuBarManager)
    }

    private func presentInline(on revealScreen: NSScreen?, origin: RevealOrigin, forcingInline: Bool, in menuBarManager: MenuBarManager) {
        closeRebrabBar(handingOver: name, in: menuBarManager)
        // The reveal's cause and display go with it, for its room (RebrabSectionController+RevealRoom).
        (menuBarManager.sectionController as? RebrabSectionController)?.pendingReveal = (origin, revealScreen?.displayID, forcingInline)
        if name == .alwaysHidden { HeldSectionReveals.current?.alwaysHiddenOpens() }
        menuBarManager.sectionController.show(name)
        switch name {
        case .visible, .hidden:
            for section in menuBarManager.sections {
                section.desiredState = section.name == .alwaysHidden ? .hideSection : .showSection
                section.updateControlItemState(for: nil)
            }
        case .alwaysHidden:
            for section in menuBarManager.sections {
                section.desiredState = .showSection
                section.updateControlItemState(for: nil)
            }
        }
        refreshRevealedItemImages()
        menuBarManager.rehideController?.revealed(name)
    }
}

extension MenuBarSection {
    /// The icon's section, Visible, reveals Hidden, so Hidden's choice is its own.
    private func opensInRebrabBar(on displayID: CGDirectDisplayID) -> Bool {
        appState?.settings.opensInRebrabBar(name == .visible ? .hidden : name, on: displayID) == true
    }

    /// What room would free for this reveal on displayID: nothing for Always Hidden, a reveal forced inline, or without
    /// Rebrab's controller.
    private func roomFreedWidth(on displayID: CGDirectDisplayID, forcingInline: Bool, cause: RevealOrigin) -> CGFloat {
        guard name != .alwaysHidden, !forcingInline,
              let controller = appState?.menuBarManager.sectionController as? RebrabSectionController
        else { return 0 }
        return controller.revealRoomFreedWidth(on: displayID, cause: cause)
    }
}

#if DEBUG
    /// Tests of show() (MenuBarSectionShowTests): an app state without setup, which would put the control item on the bar.
    extension MenuBarSection {
        func attachForTesting(_ appState: AppState) {
            self.appState = appState
            configuration = appState.settings
        }
    }
#endif
