//
//  ThawBar+Presentation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension ThawBarPanel {
    /// Stops the closed section's countdown too, or it outlives the bar and hides a section revealed inline later.
    func resetSectionStateAfterClose(_ closingSection: MenuBarSection.Name?, closingPresentation: Bool = false) {
        guard let closingSection, let menuBarManager = appState?.menuBarManager else { return }
        menuBarManager.rehideController?.hidden(closingSection, closingPresentation: closingPresentation)
        menuBarManager.showOnHoverAllowed = true
        for section in menuBarManager.sections {
            section.desiredState = .hideSection
            section.updateControlItemState(for: nil)
        }
        // A hold that waits behind this panel comes back once it has closed (#416).
        menuBarManager.reconcileParkedHold()
    }

    func resizeToContent(on targetScreen: NSScreen? = nil, binding: ThawBarShowing.Binding) {
        guard showing.isCurrent(binding), let contentView, let screen = targetScreen ?? screen else { return }
        let ideal = contentView.intrinsicContentSize
        guard showing.isCurrent(binding), ideal.width.isFinite, ideal.height.isFinite,
              ideal.width > 0, ideal.height > 0
        else { return }
        guard ideal != frame.size || targetScreen != nil else { return }
        if ideal != frame.size {
            setFrame(NSRect(origin: frame.origin, size: ideal), for: binding)
        }
        // Reopening on another screen still needs placement when size is unchanged.
        updateOrigin(for: screen, binding: binding)
    }

    private func setFrame(_ frame: NSRect, for binding: ThawBarShowing.Binding) {
        guard showing.isCurrent(binding) else { return }
        showing.environment.setFrame(self, frame)
    }

    /// The live status window can move displays before the AX cache catches up.
    /// Consuming that icon's mouse-down would close the panel before its action toggles it open again.
    /// With the screen's top given, a click above the icon at the top of the screen counts too.
    static nonisolated func isControlItemClick(
        appKitLocation: CGPoint,
        liveControlItemFrame: CGRect?,
        liveScreenMaxY: CGFloat? = nil,
        quartzLocation: CGPoint?,
        cachedControlItemFrame: CGRect?,
        cachedScreenMinY: CGFloat? = nil
    ) -> Bool {
        if let liveControlItemFrame {
            let column = liveScreenMaxY.map { ControlItemHitColumn.appKit(liveControlItemFrame, screenMaxY: $0) } ?? liveControlItemFrame
            if column.contains(appKitLocation) {
                return true
            }
        }
        if let quartzLocation, let cachedControlItemFrame {
            let column = cachedScreenMinY.map { ControlItemHitColumn.quartz(cachedControlItemFrame, screenMinY: $0) } ?? cachedControlItemFrame
            return column.contains(quartzLocation)
        }
        return false
    }

    /// Esc: the person closed the panel by hand, so a hold that waits behind it stays closed (#416).
    func hideByHand() {
        HeldSectionReveals.current?.closedByHand()
        hide()
    }

    func hide() {
        let binding = showing.currentBinding
        if presentation == .section,
           let name = currentSection,
           let section = appState?.menuBarManager.section(withName: name)
        {
            showing.environment.hideSection(section)
        }
        if showing.currentBinding == binding { close() }
    }

    func refuseOpening(of section: MenuBarSection.Name, presentation: Presentation = .section) {
        hide()
        // Before placement, the requested section has not been published as the window's owner.
        guard presentation == .section, showing.currentBinding == nil else { return }
        resetSectionStateAfterClose(section)
        appState?.menuBarManager.revealGate.relock()
    }

    /// Takes on a presentation. A folder replacing a section presentation ends that section's unlock; a folder needs
    /// none (MB-SEC-056). Here, so every way a folder opens goes through it.
    func adoptPresentation(_ next: Presentation) {
        let outgoingSection = next == .folder && presentation == .section ? currentSection : nil
        presentation = next
        // Relock may synchronously ask to close a section showing. This window now belongs to the folder.
        if let outgoingSection {
            resetSectionStateAfterClose(outgoingSection, closingPresentation: true)
            appState?.menuBarManager.revealGate.relock()
        }
    }

    /// Sets how a show takes the keyboard (MB-SB-011). A shortcut show takes the keys itself, once placed (`show`). Any other
    /// show ends the session of a shortcut show it replaces and gives up its keys: ordering the panel out hands them back to the app
    /// that had them, and it is ordered in again at once, so no new entrance plays for a Bar that never closed.
    func settleKeyboard(triggeredByHotkey: Bool) {
        acceptsKeyboard = triggeredByHotkey
        guard !triggeredByHotkey else { return }
        if showing.environment.isKey(self) {
            orderOut(nil)
            orderFrontRegardless()
        }
        keyboardFocus.endSession()
    }
}
