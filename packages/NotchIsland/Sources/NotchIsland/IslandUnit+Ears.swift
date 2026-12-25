//
//  IslandUnit+Ears.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// The left ear: whether it fits beside the settled menus, where it is drawn, and the re-read of
/// the menu frame as the pointer enters it (ADR 0016 §1).
extension IslandUnit {
    /// Whether the left ear may draw now: a notch's, with the settled menus ending left of it.
    var leftEarFits: Bool {
        !screen.isCapsule && IslandGeometry.leftEarFits(
            applicationMenuFrame: controller.applicationMenuFrame(screen.screen),
            metrics: screen.metrics,
            earWidth: max(0, controller.earWidth)
        )
    }

    /// The drawn left ear, beside the notch within the bar, or nil while none is drawn.
    var leftEarRect: CGRect? {
        guard !screen.isCapsule, appliedState.drawsPanel else { return nil }
        let notch = screen.metrics.notch
        let ears = appliedState == .compact ? appliedBody : appliedNeck
        guard let ears, ears.minX < notch.minX - 0.5 else { return nil }
        return CGRect(x: ears.minX, y: notch.minY, width: notch.minX - ears.minX, height: notch.height)
    }

    var drawsLeftEar: Bool {
        leftEarRect != nil
    }

    /// Whether this Island sits beside the app's menus: a drawn left ear, or the capsule's pill.
    var needsMenuFrameBackstops: Bool {
        drawsLeftEar || (screen.isCapsule && visibility == .shown)
    }

    /// The capsule's pill is its tracking window, real pixels over the bar's middle; while the
    /// bar isn't shown (full screen, or auto-hidden) it is ordered out, so it never sits over an
    /// app's content or takes its clicks. Over a notch the window stays: no content is there.
    func syncCapsuleTracking() {
        guard screen.isCapsule else { return }
        let shows = visibility == .shown
        guard shows != tracking.isVisible else { return }
        if shows {
            tracking.orderFrontRegardless()
        } else {
            tracking.orderOut(nil)
        }
        // The pill's rect leaves, or rejoins, the reveal exclusion, and the backstops and the glue's
        // item following follow whether it shows.
        controller.unitDidChangeState(self)
    }

    /// Entering the drawn left ear re-reads the menu frame, so menus that grew under it since
    /// the last read take it back (ADR 0016 §1). The ear has a tracking area of its own, so the
    /// entry arrives even when the pointer comes from the notch.
    func noteLeftEarEntry() {
        let point = controller.pointerLocation()
        let inEar = leftEarRect.map { $0.insetBy(dx: 0, dy: -1).contains(point) } ?? false
        let entered = inEar && !pointerInLeftEar
        // Recorded before the re-read, which may take the ear away (and reset this) at once.
        pointerInLeftEar = inEar
        if entered {
            controller.onMenuFrameRecheck?(screen.screen)
        }
        // A re-read may have taken the ear away. Below the bar, moving
        // into the preview itself must not switch it to the other activity.
        if point.y >= screen.metrics.notch.minY - 1 {
            selectPreview(leading: pointerInLeftEar && leftEarRect != nil)
        }
    }

    func selectPreview(leading: Bool) {
        guard model.previewsLeading != leading else { return }
        model.previewsLeading = leading
        if appliedState == .preview { controller.onVisibleContentChange?() }
        let wasEligible = machine.canPreview
        machine.canPreview = model.previewed.map(controller.content.previewable) ?? false
        guard pointerInside, !machine.isOpen else { return }
        if machine.canPreview != wasEligible, machine.settings.previewsOnHover {
            // Moving between an ordinary activity and a non-previewable tour
            // step changes the hover action without leaving the tracking window.
            handle(.pointerExited)
            handle(.pointerEntered)
        } else if machine.isPreviewing {
            apply()
        }
    }
}
