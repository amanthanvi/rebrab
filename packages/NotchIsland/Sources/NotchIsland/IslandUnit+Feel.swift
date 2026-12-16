//
//  IslandUnit+Feel.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The body's appearance (NS-SURF-012) and the pointer's own motion, which the hover haptic
/// (NS-SURF-024) needs to tell a real entry from the Island growing under a resting pointer.
extension IslandUnit {
    /// The pointer itself moved: the next settle may count an entry as real.
    func notePointerMotion() {
        pointerMoved = true
    }

    /// Paints the body as the appearance and the display options say.
    func applyAppearance() {
        model.appearance = controller.feel.effectiveAppearance
    }
}

extension IslandController {
    /// The controller's feel, wired to repaint every unit when the appearance changes.
    func makeFeel() -> IslandFeel {
        let feel = IslandFeel()
        feel.onAppearanceChange = { [weak self] in self?.units.values.forEach { $0.applyAppearance() } }
        return feel
    }

    /// The pointer itself moved (a mouse move while Rebrab is active): every unit notes the
    /// motion, then looks at where the pointer is.
    func pointerDidMove() {
        units.values.forEach { $0.notePointerMotion() }
        recheckPointer()
    }
}
