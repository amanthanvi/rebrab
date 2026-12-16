//
//  MenuBarSection+RebrabBarPresentation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension MenuBarManager {
    func usesBarForOverflow(on displayID: CGDirectDisplayID, section: MenuBarSection.Name, forAlwaysShow: Bool) -> Bool {
        if !forAlwaysShow, self.section(withName: section)?.isPresentedInBar == true { return true }
        guard forAlwaysShow || appState?.settings.thawBar.useThawBarOnNativeOverflow != false else { return false }
        return sectionController.isNativeOverflowActive(on: displayID)
    }
}

extension MenuBarSection {
    var isPresentedInBar: Bool {
        let presentedName = name == .alwaysHidden ? Name.alwaysHidden : Name.hidden
        guard let panel = menuBarManager?.thawBarPanelIfCreated else { return false }
        return panel.presentation == .section && panel.currentSection == presentedName
    }

    /// The pointer shortcut can replace an inline reveal. Other shortcuts close either presentation.
    func isPresented(for shortcut: SectionShortcut?) -> Bool {
        shortcut == .barAtPointer ? isPresentedInBar : !isHidden
    }

    /// Opens the Rebrab Bar for the reveal, closing any section left revealed inline, which would stay expanded behind it.
    /// - Parameter restore: Zen's end restoring a panel (#416): fenced before any effect here, and at the panel's install
    ///   and order-front beside its own showing check.
    func presentInRebrabBar(
        on screen: NSScreen,
        fit: RevealFit,
        triggeredByHotkey: SectionShortcut?,
        in menuBarManager: MenuBarManager,
        restore: (@MainActor () -> Bool)? = nil
    ) {
        guard restore?() != false else { return }
        if !fit.prefersRebrabBar {
            if fit.automaticRebrabBar {
                diagLog.info("Using the Rebrab Bar for macOS overflow")
            } else {
                diagLog.info("Using the Rebrab Bar because an inline reveal may not fit")
            }
        }
        // A held inline Hidden this panel displaces, whoever opened it, waits behind it and comes back when it closes (#416).
        if menuBarManager.sectionController.revealedSection == .hidden { HeldSectionReveals.current?.waitBehindPanel() }
        if menuBarManager.sectionController.revealedSection != nil { menuBarManager.sectionController.hideRevealedSections() }
        for section in menuBarManager.sections {
            section.desiredState = section.name == .visible ? .showSection : .hideSection
            section.updateControlItemState(for: nil)
        }
        #if DEBUG
            if let present = Self.rebrabBarForTesting { return present(name) }
        #endif
        let panel = menuBarManager.thawBarPanel
        panel.showing.restoreRemainsCurrent = restore
        defer { panel.showing.restoreRemainsCurrent = nil }
        if panel.show(section: name == .alwaysHidden ? .alwaysHidden : .hidden, on: screen, triggeredByHotkey: triggeredByHotkey) {
            menuBarManager.rehideController?.revealed(name)
        }
    }
}
