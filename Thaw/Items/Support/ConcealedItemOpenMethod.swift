//
//  ConcealedItemOpenMethod.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics

/// Apps differ in which concealed-menu methods they answer.
/// Moving beside Thaw is unsafe: the agent refuses the concealed move back, stranding the item.
///
/// A left click reaches the item once. A press on an item that opens nothing, such as a toggle, looks the same as a
/// press the app ignored, so a later method runs only when the one before it sent nothing.
nonisolated enum ConcealedItemOpenMethod: String, CaseIterable, Sendable {
    /// Accessibility press on the item, shown where it sits for the press: a press on an
    /// item the bar does not draw leaves the bar stuck on screen whenever it should hide.
    case pressInPlace
    /// Reveal the item where it sits and press the element drawn there, without moving the
    /// pointer. Items learned as revealInPlace, which also clicked for real, are no longer read:
    /// starting them here would fail one that needs the click, so they start over.
    case revealAndPress
    /// Reveal the item where it sits and click it for real, which moves the pointer.
    case revealAndClick
    /// AXShowMenu on the parked item, the menu a right click opens. Right clicks only.
    case showMenuInPlace

    /// The methods to try in turn, each only if the one before it sent nothing. Methods in one attempt share a reveal,
    /// so the item isn't hidden in between.
    ///
    /// A left click is the real click unless a press is expected to open the item (`plannedOpenMethod`): some apps take a
    /// press and ignore it. Right clicks skip press, which opens the default action; showInMenuBar reveals first.
    ///
    /// A press opens the menu on the active menu bar, so an item opened from another display
    /// takes the real click on that display's bar first and keeps its in-place method as a fallback.
    ///
    /// An item macOS has folded behind its » is opened in place only: its frame is MenuBarAgent's overflow
    /// stack, where a reveal draws nothing of it, so neither a press nor a click at that frame may run.
    ///
    /// A click with modifiers (ItemClickModifiers) is the real click alone: a press can't carry them and would do the
    /// plain action, and nothing learned for the plain click applies. A folded item gets nothing, for the same reason.
    static func openAttempts(
        for mouseButton: CGMouseButton,
        learned: ConcealedItemOpenMethod?,
        showInMenuBar: Bool = false,
        onAnotherDisplay: Bool = false,
        folded: Bool = false,
        modifiers: ItemClickModifiers = []
    ) -> [[ConcealedItemOpenMethod]] {
        if !modifiers.isEmpty {
            return folded ? [] : [[.revealAndClick]]
        }
        if folded {
            return [[mouseButton == .right ? .showMenuInPlace : .pressInPlace]]
        }
        if onAnotherDisplay {
            return [[.revealAndClick], [mouseButton == .right ? .showMenuInPlace : .pressInPlace]]
        }
        if mouseButton == .right {
            return showInMenuBar ? [[.revealAndClick], [.showMenuInPlace]] : [[.showMenuInPlace], [.revealAndClick]]
        }
        let pressThenClick: [ConcealedItemOpenMethod] = [.revealAndPress, .revealAndClick]
        return switch learned {
        case .pressInPlace: showInMenuBar ? [pressThenClick, [.pressInPlace]] : [[.pressInPlace], pressThenClick]
        case .revealAndPress: [pressThenClick, [.pressInPlace]]
        // A right click's method would open the wrong menu, so it counts as nothing learned.
        case .revealAndClick, .showMenuInPlace, nil: [[.revealAndClick], [.pressInPlace]]
        }
    }
}

extension ConcealedItemOpenMethod {
    /// The method's case name for public unified logs (#420): a fixed set that names no app or item.
    nonisolated var logToken: String { rawValue }
}
