//
//  DragMembershipBaseline.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

/// What the stored weights read as when the user's ⌘-drag started, so the read after the drop adopts only what it moved.
/// Quick successive drags share the first drag's reading, and one read after the last drop covers them all.
@MainActor
final class DragMembershipBaseline<Baseline> {
    /// Reads the stored weights now; nil when they can't be read in order.
    var read: () -> Baseline? = { nil }

    /// Cancels a membership read still waiting from an earlier drag.
    var cancelPendingRead: () -> Void = {
        // Nothing is pending until the owner supplies a read that can be cancelled.
    }

    private(set) var baseline: Baseline?

    /// The items the user grabbed in these drags. A drop shifts the stored weights of
    /// its neighbours too, so only these may change section. Nil once a drag started
    /// on an item that couldn't be named, which leaves every crossing item eligible.
    private(set) var pressed: Set<MenuBarItemTag>? = []
    /// Every item these drags grabbed that could be named, even after one couldn't (pressed is nil then).
    private(set) var grabbedTags: Set<MenuBarItemTag> = []
    /// How many of these drags grabbed an item that couldn't be named, even from where it was pressed.
    private(set) var unreadGrabs = 0
    /// Where the last command-press was (HIDEventManager.notePressForItemDrag), for the drag it starts.
    var pressLocation: CGPoint?
    /// Whether Always Hidden was out when the last drag stopped, read at the stop before anything it runs, such as the
    /// restore Zen's end held (MB-REV-016), changes it; nil until a stop records it. The drag's end reads it once.
    var alwaysHiddenShownAtDrop: Bool?
    /// What each grabbed item's own grab had unlocked (live global section grants), so the drop's adoption may record a
    /// move out of a section that rehid since, and no other (MB-SEC-056). Per grab, never shared across coalesced drags.
    private(set) var unlockProofs: [MenuBarItemTag: RevealGate.DragUnlockProof] = [:]

    /// - Parameter tag: the item grabbed: the one under the press, or the one recovered from where it was pressed
    ///   (MenuBarItemManager.noteDragStarted), which the drop-side reader then reads as any grab.
    /// - Parameter proof: what was unlocked as it was grabbed; nil when nothing was, which a later grab of the same item
    ///   doesn't inherit from an earlier one.
    func dragStarted(pressing tag: MenuBarItemTag? = nil, proof: RevealGate.DragUnlockProof? = nil) {
        cancelPendingRead()
        if let tag {
            pressed?.insert(tag)
            grabbedTags.insert(tag)
            unlockProofs[tag] = proof
        } else {
            pressed = nil
            unreadGrabs += 1
        }
        guard baseline == nil else { return }
        baseline = read()
    }

    func clear() {
        baseline = nil
        pressed = []
        grabbedTags = []
        unreadGrabs = 0
        unlockProofs = [:]
    }
}
