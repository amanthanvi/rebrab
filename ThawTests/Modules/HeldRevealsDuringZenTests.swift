//
//  HeldRevealsDuringZenTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// Zen Mode keeps hidden items out of sight (#245): what a module holds shown is hidden when Zen starts, a hold made
/// during Zen shows nothing, and Zen's end shows what is still held. The holders are kept throughout.
@MainActor
@Suite("Held reveals during Zen Mode", .serialized, .scratchDefaults)
struct HeldRevealsDuringZenTests {
    @MainActor
    final class Items {
        var shown: [String] = []
        var hidden: [String] = []
        var isSuppressed = false

        lazy var holds = HeldItemReveals(
            reveal: { self.shown.append($0) }, conceal: { self.hidden.append($0) }, isSuppressed: { self.isSuppressed }
        )
    }

    @MainActor
    final class Section {
        var isRevealed = false
        var shown = 0
        var isSuppressed = false

        lazy var holds = HeldSectionReveals(
            isRevealed: { self.isRevealed },
            reveal: { self.isRevealed = true; self.shown += 1 },
            conceal: { self.isRevealed = false },
            isSuppressed: { self.isSuppressed }
        )
    }

    // MARK: The holds

    @Test("A hold made while suppressed is kept and shows nothing, until the reveals resume")
    func itemHoldDuringZen() {
        let items = Items()
        items.isSuppressed = true
        items.holds.hold("com.x:a", for: "triggers")
        #expect(items.shown.isEmpty)
        #expect(items.holds.isHeld("com.x:a"), "The holder is kept")
        items.holds.resumeReveals()
        #expect(items.shown.isEmpty, "Still suppressed: resuming shows nothing")
        items.isSuppressed = false
        items.holds.resumeReveals()
        #expect(items.shown == ["com.x:a"])
    }

    @Test("Suspending hides every held item and keeps the holders; resuming shows them again")
    func suspendKeepsTheHolders() {
        let items = Items()
        items.holds.hold("com.x:b", for: "triggers")
        items.holds.hold("com.x:a", for: "launcher")
        #expect(items.shown == ["com.x:b", "com.x:a"])
        items.isSuppressed = true
        items.holds.suspendReveals()
        #expect(items.hidden == ["com.x:a", "com.x:b"])
        #expect(items.holds.isHeld("com.x:a") && items.holds.isHeld("com.x:b"))
        items.isSuppressed = false
        items.holds.resumeReveals()
        #expect(items.shown == ["com.x:b", "com.x:a", "com.x:a", "com.x:b"])
    }

    @Test("A hold made when nothing is suppressed shows the item at once, as before")
    func itemHoldOutsideZen() {
        let items = Items()
        items.holds.hold("com.x:a", for: "triggers")
        #expect(items.shown == ["com.x:a"])
    }

    @Test("The section: a hold made while suppressed is kept and the section stays closed; it opens when Zen ends")
    func sectionHoldDuringZen() {
        let heldDidChange = HeldSectionReveals.heldDidChange
        HeldSectionReveals.heldDidChange = {}
        defer { HeldSectionReveals.heldDidChange = heldDidChange }
        let section = Section()
        section.isSuppressed = true
        section.holds.hold(for: "triggers")
        #expect(section.shown == 0 && !section.isRevealed)
        #expect(section.holds.isHeld)
        #expect(HeldSectionReveals.revealAgainIfHeld(.hidden, holds: section.holds))
        #expect(section.shown == 0, "Held, but not shown during Zen")
        section.isSuppressed = false
        #expect(HeldSectionReveals.revealAgainIfHeld(.hidden, holds: section.holds))
        #expect(section.shown == 1 && section.isRevealed)
    }

    // MARK: The manager's Zen Mode

    @Test("Zen on conceals what is held and a hold during it shows nothing; Zen off shows what is still held")
    func managerZenDrivesItemHolds() {
        let manager = AppState().menuBarManager
        let items = Items()
        let holds = HeldItemReveals.make(for: manager, reveal: { items.shown.append($0) }, conceal: { items.hidden.append($0) })
        holds.makeCurrent()
        holds.hold("com.x:a", for: "triggers")
        #expect(items.shown == ["com.x:a"])

        manager.setAutomaticZenMode(true, reason: .recording)
        #expect(items.hidden == ["com.x:a"], "Zen's start hides the item the hold showed")
        holds.hold("com.x:b", for: "triggers")
        #expect(items.shown == ["com.x:a"], "A hold made during Zen shows nothing")
        #expect(holds.isHeld("com.x:a") && holds.isHeld("com.x:b"))

        manager.setAutomaticZenMode(false, reason: .recording)
        #expect(items.shown == ["com.x:a", "com.x:a", "com.x:b"], "Zen's end shows both")
    }

    @Test("Zen on and off with a held section: the section opens at Zen's end even though it was closed before it")
    func managerZenDrivesSectionHolds() {
        let heldDidChange = HeldSectionReveals.heldDidChange
        HeldSectionReveals.heldDidChange = {}
        let previous = HeldSectionReveals.current
        defer {
            HeldSectionReveals.heldDidChange = heldDidChange
            HeldSectionReveals.current = previous
        }
        let manager = AppState().menuBarManager
        var shown = 0
        let holds = HeldSectionReveals.make(for: manager, showHidden: { _, _ in shown += 1 })
        holds.makeCurrent()

        manager.setAutomaticZenMode(true, reason: .recording)
        holds.hold(for: "triggers")
        #expect(shown == 0, "A hold made during Zen shows nothing")
        manager.setAutomaticZenMode(false, reason: .recording)
        #expect(shown == 1, "Zen's end shows it")
    }
}
