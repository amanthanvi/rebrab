//
//  IslandUnit+Keyboard.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

extension IslandUnit {
    /// Closing, switching pages or reopening retires even the last view of a retracting tray.
    /// A keyboard shortcut applies to this presentation alone, on this screen alone.
    func bindPage(requested: ModuleID?) {
        invalidatePage()
        guard let page = model.selectedPage else { return }
        let generation = model.pageID
        let request = TrayPageRequest(direct: wantsKeyboard && requested == page)
        model.trayInteraction = NotchTrayInteraction(
            claimKeyboard: { [weak self] in
                guard let self, let panel = activePanel(generation) else { return false }
                let previouslyAllowed = panel.takesKeyboard
                panel.takeKeyboard(onPress: true)
                guard panel.isKeyWindow, activePanel(generation) === panel else {
                    if !previouslyAllowed { panel.releaseKeyboard() }
                    return false
                }
                wantsKeyboard = true
                return true
            },
            consumePageRequest: { [weak self] in
                guard request.consume(), let self, wantsKeyboard else { return false }
                return activePanel(generation)?.isKeyWindow == true
            }
        )
    }

    func invalidatePage() {
        model.pageID = UUID()
        model.trayInteraction = NotchTrayInteraction()
    }

    private func activePanel(_ generation: UUID) -> IslandPanel? {
        guard let panel, panel.isVisible, model.pageID == generation, machine.isOpen, !machine.isDragging,
              appliedState == .expanded, !controller.isOpeningBlocked(), controller.units[screen.displayID] === self
        else { return nil }
        return panel
    }
}

@MainActor
private final class TrayPageRequest {
    private var pending: Bool

    init(direct: Bool) {
        pending = direct
    }

    func consume() -> Bool {
        defer { pending = false }
        return pending
    }
}
