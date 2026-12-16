//
//  ThawBarVisiblePartTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SB-011: the Visible part of the Rebrab Bar's listing is the Visible items a click on the bar reaches now. Pure: every set and
/// geometry is passed in, so each exclusion is one case, and the invariant ties the part to `opensAtItsFrame`.
@MainActor
@Suite("Rebrab Bar's Visible part")
struct ThawBarVisiblePartTests {
    private let screens = [CGRect(x: 0, y: 0, width: 2000, height: 1000)]

    private func item(_ bundle: String, _ title: String, x: CGFloat, window: CGWindowID? = nil, namespace: MenuBarItemTag.Namespace? = nil) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace ?? .string(bundle), title: title, instanceIndex: 0),
            windowID: window ?? CGWindowID(max(0, x)) + 1, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    private func inputs(
        concealed: Set<String> = [], folded: Set<String> = [], notShown: Set<MenuBarItemTag> = [], overflow: [CGRect] = []
    ) -> ThawBarVisiblePart.Inputs {
        ThawBarVisiblePart.Inputs(concealed: concealed, folded: folded, notShown: notShown, overflowBounds: overflow, screens: screens)
    }

    private func titles(_ items: [MenuBarItem]) -> [String] {
        items.map(\.title).map { $0 ?? "" }
    }

    @Test("Drawn, actionable items are listed in the order given")
    func listsTheDrawnItemsInOrder() {
        let bucket = [item("com.a", "A", x: 100), item("com.b", "B", x: 200), item("com.c", "C", x: 300)]
        #expect(titles(ThawBarVisiblePart.items(from: bucket, inputs: inputs())) == ["A", "B", "C"])
    }

    @Test("Control items, clones, stale spacers and folders, and stand-ins are omitted")
    func leavesOutWhatCannotBeActedOn() {
        let own = ThawMenuBarIdentity.bundleIdentifier
        let slot = ItemStandInSlot.all[0]
        let bucket = [
            item("com.a", "A", x: 100),
            item(own, ControlItemIdentifier.visible.rawValue, x: 200, namespace: .thaw),
            item("com.x", "System Status Item Clone", x: 300),
            item(own, MenuBarSpacerManager.autosavePrefix + "one", x: 400, namespace: .thaw),
            item(own, GroupFolders.autosavePrefix + UUID().uuidString, x: 500, namespace: .thaw),
            item(slot.bundleIdentifier, slot.autosaveName, x: 600),
        ]
        #expect(titles(ThawBarVisiblePart.items(from: bucket, inputs: inputs())) == ["A"])
    }

    @Test("A current folder in the Visible part keeps its position and follows concealment and overflow rules")
    func listsCurrentFolders() {
        let name = GroupFolders.autosaveName(for: UUID())
        let folder = item(ThawMenuBarIdentity.bundleIdentifier, name, x: 200, namespace: .thaw)
        let bucket = [item("com.a", "A", x: 100), folder, item("com.b", "B", x: 300)]
        var state = inputs()
        #expect(titles(ThawBarVisiblePart.items(from: bucket, inputs: state)) == ["A", "B"])
        state.folderNames = [name]
        #expect(titles(ThawBarVisiblePart.items(from: bucket, inputs: state)) == ["A", name, "B"])
        state.folded = [folder.canonicalIdentifier]
        #expect(titles(ThawBarVisiblePart.items(from: bucket, inputs: state)) == ["A", "B"])
        state.folded = []
        state.concealed = [folder.canonicalIdentifier]
        #expect(titles(ThawBarVisiblePart.items(from: bucket, inputs: state)) == ["A", "B"])
    }

    @Test("A concealed item is left out; the set holds canonical identifiers, as the section controller publishes it")
    func leavesOutConcealedItems() {
        let plain = item("com.a", "A", x: 100)
        let stats = item("eu.exelban.Stats", "CPU 34%", x: 200)
        let concealed: Set = [plain.canonicalIdentifier, stats.canonicalIdentifier]
        #expect(titles(ThawBarVisiblePart.items(from: [plain, stats, item("com.c", "C", x: 300)], inputs: inputs(concealed: concealed))) == ["C"])
    }

    @Test("An item in the folded set a press checks is left out, whichever display folded it")
    func leavesOutFoldedItems() {
        let folded = item("eu.exelban.Stats", "CPU 34%", x: 100)
        let other = item("com.b", "B", x: 200)
        let part = ThawBarVisiblePart.items(from: [folded, other], inputs: inputs(folded: [folded.canonicalIdentifier]))
        #expect(titles(part) == ["B"], "listed as a tile whose click is refused otherwise")
    }

    @Test("Items macOS isn't drawing are left out: not-shown, off the bar, on another's seat, off every display, on the »")
    func leavesOutUndrawnItems() {
        let drawn = item("com.drawn", "Drawn", x: 300)
        let notShown = item("com.notshown", "NotShown", x: 400)
        let parked = item("com.parked", "Parked", x: -1, window: 55)
        // Two items on one seat: each is the other's phantom, so neither is trusted.
        let phantomA = item("com.phantoma", "PhantomA", x: 100, window: 11)
        let phantomB = item("com.phantomb", "PhantomB", x: 100, window: 12)
        let offscreen = item("com.off", "Off", x: 5000)
        let behindChevron = item("com.chevron", "Chevron", x: 700)
        let chevron = CGRect(x: 700, y: 0, width: 20, height: 24)
        let bucket = [drawn, notShown, parked, phantomA, phantomB, offscreen, behindChevron]
        let part = ThawBarVisiblePart.items(from: bucket, inputs: inputs(notShown: [notShown.tag], overflow: [chevron]))
        #expect(titles(part) == ["Drawn"])
    }

    @Test("Every listed item is one the press path reads as opening at its frame: its own section, concealment, not-shown and folded reads")
    func everyListedItemOpensAtItsFrame() {
        let appState = AppState(defaultsStore: ScratchSuites(prefix: "ThawBarVisiblePart").store())
        let controller = RecordingSectionController()
        appState.menuBarManager.sectionController = controller
        let manager = appState.itemManager
        let bucket = (0 ..< 5).map { item("com.i\($0)", "I\($0)", x: CGFloat(100 + $0 * 40)) }
        for member in bucket { controller.itemSections[member.uniqueIdentifier] = .visible }
        let folded: Set = [bucket[2].canonicalIdentifier]
        manager.itemsNotShownOnBarTags = [bucket[3].tag]
        let part = ThawBarVisiblePart.items(from: bucket, inputs: inputs(folded: folded, notShown: manager.itemsNotShownOnBarTags))
        #expect(titles(part) == ["I0", "I1", "I4"])
        ConcealedPress.$folded.withValue(folded) {
            for listed in part {
                #expect(MenuBarItemManager.opensAtItsFrame(
                    section: controller.section(for: listed),
                    isEffectivelyConcealed: controller.isEffectivelyConcealed(listed),
                    isNotShown: manager.itemsNotShownOnBarTags.contains(listed.tag),
                    isFolded: manager.isFoldedTile(listed)
                ), "\(listed.logString) is listed but a click on it wouldn't open it at its frame")
            }
            #expect(manager.isFoldedTile(bucket[2]), "the press path reads the folded item as folded")
        }
    }

    @Test("The part is withheld while the fold listing is pending, unknown or unnamed, and only then")
    func withholdsOnAnUntrustedListing() {
        let main = CGMainDisplayID()
        func withheld(_ presence: NativeOverflowPresence?) -> Bool {
            ThawBarVisiblePart.isWithheld(presence: presence, on: main, isSettingsProcess: false)
        }
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [main], state: { _ in .inactive })
        #expect(!withheld(presence), "the engine answered that no overflow shows here: nothing is folded")
        #expect(withheld(nil), "no presence says nothing, so the part waits")
        presence.refresh(displays: [main]) { _ in true }
        #expect(withheld(presence), "overflow shows and nothing has been listed: unknown")
        presence.setFoldedForTesting(["com.f:F"], on: main)
        #expect(!withheld(presence), "a current listing that names what is folded")
        presence.setFoldedForTesting(["com.f:F"], on: main, unnamed: 2)
        #expect(withheld(presence), "some of what is folded can't be named")
        presence.setFoldedForTesting([], on: main)
        #expect(withheld(presence), "overflow shows and the listing named nothing")
    }

    @Test("A missing answer is `can't tell` in the app and nothing in the settings process; an explicit `can't tell` withholds in both")
    func missingAnswers() {
        let main = CGMainDisplayID()
        #expect(ThawBarVisiblePart.isWithheld(answer: nil, missingIsUnknown: true))
        #expect(!ThawBarVisiblePart.isWithheld(answer: nil, missingIsUnknown: false))
        #expect(ThawBarVisiblePart.isWithheld(answer: .unknown, missingIsUnknown: false))
        #expect(!ThawBarVisiblePart.isWithheld(answer: .inactive, missingIsUnknown: true))
        #expect(!ThawBarVisiblePart.isWithheld(answer: .active(controls: []), missingIsUnknown: true))
        let empty = NativeOverflowPresence()
        #expect(ThawBarVisiblePart.isWithheld(presence: empty, on: main, isSettingsProcess: false))
        #expect(!ThawBarVisiblePart.isWithheld(presence: empty, on: main, isSettingsProcess: true))
    }

    @Test("Each of the three untrusted answers withholds on its own")
    func eachAnswerWithholds() {
        #expect(ThawBarVisiblePart.isWithheld(pending: true, unknown: false, unnamed: false))
        #expect(ThawBarVisiblePart.isWithheld(pending: false, unknown: true, unnamed: false))
        #expect(ThawBarVisiblePart.isWithheld(pending: false, unknown: false, unnamed: true))
        #expect(!ThawBarVisiblePart.isWithheld(pending: false, unknown: false, unnamed: false))
    }
}
