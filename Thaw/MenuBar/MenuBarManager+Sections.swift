//
//  MenuBarManager+Sections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import MenuBarModel

extension MenuBarManager {
    /// Every section name is present; the optional supports caller chaining.
    func section(withName name: MenuBarSection.Name) -> MenuBarSection? {
        sections.first { $0.name == name }
    }

    func controlItem(withName name: MenuBarSection.Name) -> ControlItem? {
        section(withName: name)?.controlItem
    }

    /// Panels observe reveals without holding a platform type; emits nothing without an engine.
    var revealedSectionChanges: AnyPublisher<MenuBarSectionName?, Never> {
        sectionController.revealedSectionChanges
    }

    /// A swap from the hotkey, the menu, the Swap Bar or an icon click. It moves Hidden's items into Visible, so a
    /// locked Hidden asks first, and the swap runs once authorized (MB-SEC-056, wringer 01#8). Each invocation
    /// carries its own per-operation ``RevealGate.SwapAuthorization`` by value without touching global section grants.
    /// A profile's swap state is applied as profiles are, without asking. Returns whether the swap started now.
    /// toggle stands in for toggleSwap() in tests, and refuse for the HUD.
    ///
    /// During Zen Mode a swap isn't entered, from any caller, since it shows Hidden's items; swapping back is allowed
    /// (MB-REV-016). Whether the person may swap during Zen is theirs to decide; until then it's refused.
    @discardableResult
    func requestSwap(
        appState given: AppState? = nil,
        toggle: (@MainActor () -> Bool)? = nil,
        makeEnvironment: (@MainActor (AppState, MenuBarManager, RevealGate.SwapAuthorization) -> SwapEnvironment)? = nil,
        refuse: @MainActor (LocalizedStringResource) -> Void = { RebrabHUD.show(symbol: "moon.zzz.fill", text: $0) },
        refuseHeld: @MainActor (String) -> Void = { RebrabHUD.show(symbol: "exclamationmark.triangle", text: "\($0)") }
    ) -> Bool {
        if isZenModeActive, !isSwapped {
            refuse("Zen Mode is on")
            return false
        }
        // Before the lock asks: no swap, and no swap back, commits while the saved layout is held (#474), so none is asked
        // about. A swap back says how to end the swap.
        if let hold = layoutHold {
            refuseHeld(HeldLayoutText.swapRefused(newer: hold.newerVersion, back: isSwapped))
            return false
        }
        return requestSwapAuthorized { [weak self] authorization in
            if let toggle {
                return toggle()
            }
            return self?.toggleSwap(authorization: authorization, appState: given, makeEnvironment: makeEnvironment) ?? false
        }
    }

    @discardableResult
    func requestSwapAuthorized(
        _ start: @escaping @MainActor (RevealGate.SwapAuthorization) -> Bool
    ) -> Bool {
        if let authorization = revealGate.immediateSwapAuthorization() {
            return start(authorization)
        }
        Task { [weak self] in
            guard let self, let authorization = await revealGate.authorizeSwap() else { return }
            _ = start(authorization)
        }
        return false
    }

    /// Preassign stand-ins before creation so they are not born into a concealed section.
    func assignSection(_ section: MenuBarSection.Name, identifier: String) {
        sectionController.setSection(section, identifier: identifier)
    }
}
