//
//  HeldSectionRevealsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Held section reveals")
struct HeldSectionRevealsTests {
    @MainActor
    final class Section {
        var isRevealed = false
        var revealCount = 0
        var concealCount = 0
        var isSuppressed = false

        lazy var holds = HeldSectionReveals(
            isRevealed: { self.isRevealed },
            reveal: {
                self.isRevealed = true
                self.revealCount += 1
            },
            conceal: {
                self.isRevealed = false
                self.concealCount += 1
            },
            isSuppressed: { self.isSuppressed }
        )
    }

    @Test("The first hold opens the section and the last release closes it")
    func holdAndRelease() {
        let section = Section()
        section.holds.hold(for: "a")
        section.holds.hold(for: "b")
        #expect(section.isRevealed)
        #expect(section.revealCount == 1)
        section.holds.release(for: "a")
        #expect(section.isRevealed, "Another holder still has it open")
        section.holds.release(for: "b")
        #expect(!section.isRevealed)
        #expect(section.concealCount == 1)
    }

    @Test("A section you had open yourself stays open when the hold ends")
    func userRevealWins() {
        let section = Section()
        section.isRevealed = true
        section.holds.hold(for: "a")
        #expect(section.revealCount == 0)
        section.holds.release(for: "a")
        #expect(section.isRevealed)
        #expect(section.concealCount == 0)
    }

    @Test("A section you close by hand during a hold stays closed when the hold ends")
    func userHideWins() {
        let section = Section()
        section.holds.hold(for: "a")
        section.isRevealed = false
        section.holds.release(for: "a")
        #expect(section.concealCount == 0)
        #expect(!section.isRevealed)
    }

    @Test("Releasing what was never held, or twice, does nothing")
    func strayRelease() {
        let section = Section()
        section.holds.release(for: "a")
        section.holds.hold(for: "a")
        section.holds.release(for: "a")
        section.holds.release(for: "a")
        #expect(section.concealCount == 1)
    }

    @Test("A module that quits lets go of its hold, and the automatic rehide waits while held")
    func quitAndRehide() {
        let section = Section()
        section.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        #expect(HeldSectionReveals.mayConceal(.hidden))
        section.holds.hold(for: "module")
        #expect(!HeldSectionReveals.mayConceal(.hidden))
        #expect(HeldSectionReveals.mayConceal(.alwaysHidden), "A hold keeps only the hidden section open")
        // Visible's close closes Hidden too, so it waits with it (#416, R472c S7).
        #expect(!HeldSectionReveals.mayConceal(.visible))
        section.holds.releaseAll(for: "module")
        #expect(HeldSectionReveals.mayConceal(.visible))
        #expect(HeldSectionReveals.mayConceal(.hidden))
        #expect(!section.isRevealed)
    }

    /// The app's holds against a menu bar manager whose section controller is a fake, with the show itself
    /// recorded, and the reveal published the way the live controller publishes it.
    @MainActor
    final class Bar {
        let manager = MenuBarManager()
        let controller = RecordingSectionController()
        let revealed = PassthroughSubject<MenuBarSectionName?, Never>()
        var shows: [Bool] = []
        var keptMenusDuringShow: [Bool] = []

        init(hiddenOnTheBar: Bool) {
            controller.hiddenSections = hiddenOnTheBar ? [.hidden, .alwaysHidden] : [.alwaysHidden]
            manager.sectionController = controller
            manager.revealAttribution.observe(revealed.eraseToAnyPublisher())
        }

        lazy var holds = HeldSectionReveals.make(for: manager) { [unowned self] _, forcingInline in
            shows.append(forcingInline)
            revealed.send(.hidden)
            keptMenusDuringShow.append(manager.revealAttribution.revealKeepsApplicationMenus)
            controller.hiddenSections.remove(.hidden)
        }
    }

    @Test("A hold reveals on the bar itself, inside a module hold that keeps the app menus")
    func holdRevealsInlineKeepingMenus() {
        let bar = Bar(hiddenOnTheBar: true)
        bar.holds.hold(for: "module.a")
        #expect(bar.shows == [true], "Forced onto the bar, never a plain show the Rebrab Bar panel could take")
        #expect(bar.keptMenusDuringShow == [true])
        #expect(bar.manager.revealAttribution.revealKeepsApplicationMenus)
        #expect(bar.manager.revealAttribution.reconcileCause == .policyReveal, "The reveal is Thaw's own, not the user's")
        bar.holds.hold(for: "module.b")
        #expect(bar.shows == [true], "Once the bar shows it, a second hold doesn't reveal again")
    }

    @Test("Whether the section is revealed comes from the bar, not from the section, which counts an open panel as shown")
    func revealedReadsTheBar() {
        // The bar already shows Hidden, though the section itself reads hidden here (no panel or setup in a test).
        let bar = Bar(hiddenOnTheBar: false)
        #expect(bar.manager.section(withName: .hidden)?.isHidden == true)
        bar.holds.hold(for: "module.a")
        #expect(bar.shows.isEmpty, "Already on the bar, so nothing to reveal")
        #expect(bar.holds.isHeld)
    }

    @Test("When Zen ends during a hold, Hidden comes back through the hold, on the bar; otherwise Zen shows it as before")
    func zenRestoresThroughTheHold() {
        let bar = Bar(hiddenOnTheBar: true)
        #expect(!HeldSectionReveals.revealAgainIfHeld(.hidden, holds: bar.holds))
        #expect(bar.shows.isEmpty)
        bar.holds.hold(for: "module.a")
        // Zen hid the section on the bar.
        bar.controller.hiddenSections.insert(.hidden)
        #expect(HeldSectionReveals.revealAgainIfHeld(.hidden, holds: bar.holds))
        #expect(bar.shows == [true, true])
        #expect(HeldSectionReveals.revealAgainIfHeld(.hidden, holds: bar.holds))
        #expect(bar.shows == [true, true], "Already back on the bar: nothing more to do")
        #expect(!HeldSectionReveals.revealAgainIfHeld(.alwaysHidden, holds: bar.holds), "A hold keeps only Hidden")
        #expect(!HeldSectionReveals.revealAgainIfHeld(.hidden, holds: nil))
    }
}
