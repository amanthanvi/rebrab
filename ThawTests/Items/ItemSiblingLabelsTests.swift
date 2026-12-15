//
//  ItemSiblingLabelsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-029: an app's items that would all show its name get distinct display-only labels (ItemSiblingLabels).
@MainActor
@Suite(.serialized)
struct ItemSiblingLabelsTests {
    private static let app = "RebrabGateB"

    private func item(_ title: String?, tagTitle: String, x: CGFloat, instance: Int = 0, pid: pid_t = 22, bundle: String = "com.example.b") -> MenuBarItem {
        let namespace = MenuBarItemTag.Namespace.string(bundle)
        let windowID = MenuBarItemAXProvider.syntheticWindowID(namespace: namespace, title: tagTitle, instanceIndex: instance)
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: tagTitle, windowID: windowID, instanceIndex: instance),
            windowID: windowID, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 32, height: 24), title: title, isOnScreen: true
        )
    }

    /// B's two unnamed items as the walk records them: `Item-0` and `Item-1`, with no text of their own.
    private func unnamedPair(leftX: CGFloat = 1300, rightX: CGFloat = 1340) -> [MenuBarItem] {
        [item("Item-0", tagTitle: "Item-0", x: leftX), item("Item-1", tagTitle: "Item-1", x: rightX)]
    }

    private func labels(_ items: [MenuBarItem], snapshot: MenuBarSnapshot? = nil, table: PositionTable? = nil) -> [String] {
        let labels = ItemSiblingLabels.labels(for: items, snapshot: snapshot, table: table) { _ in Self.app }
        return items.map { labels[$0.uniqueIdentifier] ?? "-" }
    }

    /// B's two items drawn at leftX and rightX beside the Clock, with no overflow; the table keys them so that the left one
    /// is `Item-1` (the order the bar draws).
    private func pairedBar(leftX: CGFloat = 1300, rightX: CGFloat = 1340) -> (MenuBarSnapshot, PositionTable) {
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: leftX, y: 0, width: 32, height: 33), ownerPID: 22, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: rightX, y: 0, width: 32, height: 33), ownerPID: 22, bundleID: "com.example.b", childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
        let predicted = ItemResolver.predictedValues(snapshot).values
        let table = PositionTable(raw: [
            "status:com.example.b::Item-1": .real(predicted[0] ?? 0),
            "status:com.example.b::Item-0": .real(predicted[1] ?? 0),
        ])
        return (snapshot, table)
    }

    @Test("Two unnamed items of one app get distinct labels, numbered left to right without a pairing")
    func twoUnnamedItemsAreDistinct() {
        #expect(labels(unnamedPair()) == ["RebrabGateB 1", "RebrabGateB 2"])
    }

    @Test("With the bar read pairing them, the numbers follow the items' Item-N keys, not where they're drawn")
    func numbersFollowThePairing() {
        let (snapshot, table) = pairedBar()
        #expect(UnnamedItems.mapping(at: "com.example.b", snapshot: snapshot, table: table).refusal == nil, "the read pairs them")
        // The left item is Item-1's, so it is number 2.
        #expect(labels(unnamedPair(), snapshot: snapshot, table: table) == ["RebrabGateB 2", "RebrabGateB 1"])
    }

    @Test("An item's own AX text wins over the number; an Item-N placeholder, an identifier or a shared text doesn't")
    func ownTextWins() {
        #expect(labels([item("Upload", tagTitle: "Upload", x: 1300), item("Item-1", tagTitle: "Item-1", x: 1340)])
            == ["RebrabGateB (Upload)", "RebrabGateB 2"])
        #expect(labels([item("com.example.b.status", tagTitle: "com.example.b.status", x: 1300), item(nil, tagTitle: "Item-0", x: 1340)])
            == ["RebrabGateB 1", "RebrabGateB 2"], "an identifier isn't a name")
        #expect(labels([item("Sync", tagTitle: "Sync", x: 1300), item("Sync", tagTitle: "Sync", x: 1340, instance: 1)])
            == ["RebrabGateB 1", "RebrabGateB 2"], "the same text twice tells nothing apart")
        #expect(labels([item("12:30", tagTitle: MenuBarItemTag.volatileTitlePlaceholder, x: 1300), item(nil, tagTitle: "Item-0", x: 1340)])
            == ["RebrabGateB 1", "RebrabGateB 2"], "a volatile title's live text")
    }

    @Test("Only an app's items that share a name are labelled: not a one-item app, Rebrab's own or Apple's")
    func onlySiblingsAreLabelled() {
        #expect(labels([item("Item-0", tagTitle: "Item-0", x: 1300)]) == ["-"])
        #expect(labels([item("Item-0", tagTitle: "Item-0", x: 1300), item("Item-0", tagTitle: "Item-0", x: 1340, pid: 23, bundle: "com.example.c")]) == ["-", "-"],
                "two apps' one item each")
        #expect(labels([item("A", tagTitle: "A", x: 1300, bundle: "com.apple.controlcenter"), item("B", tagTitle: "B", x: 1340, bundle: "com.apple.controlcenter")]) == ["-", "-"])
        // Rebrab's own: the running app's bundle (the test host's), as ThawMenuBarIdentity.owns decides.
        let own = Bundle.main.bundleIdentifier ?? ""
        #expect(labels([item("A", tagTitle: "A", x: 1300, bundle: own), item("B", tagTitle: "B", x: 1340, bundle: own)]) == ["-", "-"])
    }

    @Test("A hostile AX text (bidi overrides, isolates, zero-width marks, line breaks, 500 characters) is cleaned and capped")
    func hostileTextIsCleaned() throws {
        let hostile = "\u{202E}evil\u{2066}\u{200B} name\n\r\tnext\u{0007}" + String(repeating: "x", count: 500)
        let cleaned = try #require(ItemSiblingLabels.cleaned(hostile))
        #expect(cleaned.count == ItemSiblingLabels.maxTextLength)
        #expect(cleaned.hasPrefix("evil name next"))
        #expect(cleaned.hasSuffix("…"))
        let banned = cleaned.unicodeScalars.filter { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
        #expect(banned.isEmpty)
        #expect(ItemSiblingLabels.cleaned("\u{202E}\u{200B}\n ") == nil, "nothing left")
        #expect(labels([item(hostile, tagTitle: "Item-0", x: 1300), item(nil, tagTitle: "Item-1", x: 1340)]).first == "RebrabGateB (\(cleaned))")
    }

    @Test("Labels on: the items' identities, their keys and the section record are unchanged, and nothing is written")
    func identityIsUnchanged() {
        let items = unnamedPair(), (snapshot, table) = pairedBar()
        let directory = FileManager.default.temporaryDirectory.appending(path: "ItemSiblingLabelsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        func identities() -> [[String]] {
            items.map { [$0.uniqueIdentifier, $0.canonicalIdentifier, "\($0.tag)", "\($0.windowID)"] }
        }
        func keys() -> [ItemKey?] {
            items.map { store.resolve($0, in: table, peers: items, forWriting: false, snapshot: snapshot) }
        }
        let names = Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String]
        let (beforeIdentities, beforeKeys) = (identities(), keys())
        let record = SectionLayoutRecord(savedOrder: ["visible": items.map(\.uniqueIdentifier)])

        // Without labels both show the app's name, and the memoized names now hold it.
        let base = items[0].autoDetectedName
        #expect(items.map(MenuBarItemDisplayName.displayName(for:)) == [base, base])

        ItemSiblingLabels.publish(items, snapshot: snapshot, table: table)
        defer { ItemSiblingLabels.publish([], snapshot: nil, table: nil) }
        #expect(items.map(\.displayName) == ["\(base) 2", "\(base) 1"], "distinct while labels are on, by the pairing")
        #expect(items.map(MenuBarItemDisplayName.displayName(for:)) == ["\(base) 2", "\(base) 1"], "the cached names were dropped")

        #expect(identities() == beforeIdentities)
        #expect(keys() == beforeKeys)
        #expect(SectionLayoutRecord(savedOrder: ["visible": items.map(\.uniqueIdentifier)]).assignment == record.assignment)
        #expect(Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String] == names, "no name written")

        ItemSiblingLabels.publish([], snapshot: nil, table: nil)
        #expect(items.allSatisfy { ItemSiblingLabels.label(for: $0) == nil }, "labels live in memory only")
    }

    @Test("A label change shows at once through MenuBarItemDisplayName, which never caches a label")
    func aLabelChangeShowsThroughTheCache() {
        let items = unnamedPair(), (snapshot, table) = pairedBar(), base = items[0].autoDetectedName
        defer { ItemSiblingLabels.publish([], snapshot: nil, table: nil) }
        ItemSiblingLabels.publish(items, snapshot: snapshot, table: table)
        #expect(items.map(MenuBarItemDisplayName.displayName(for:)) == ["\(base) 2", "\(base) 1"], "numbered by the pairing")
        ItemSiblingLabels.publish(items, snapshot: nil, table: nil)
        #expect(items.map(MenuBarItemDisplayName.displayName(for:)) == ["\(base) 1", "\(base) 2"], "no read: numbered left to right")
        ItemSiblingLabels.publish([], snapshot: nil, table: nil)
        #expect(items.map(MenuBarItemDisplayName.displayName(for:)) == [base, base], "labels gone, and no label was cached")
    }

    @Test("What a swap's ⌘-drag keeps of an item (persisted in SwapMemory) is its app's name, not the label")
    func aSwapDragKeepsTheBareName() {
        let items = unnamedPair()
        defer { ItemSiblingLabels.publish([], snapshot: nil, table: nil) }
        ItemSiblingLabels.publish(items, snapshot: nil, table: nil)
        let grab = MenuBarItemManager.swapDragGrab(items[0], key: "status:com.example.b::Item-0")
        #expect(items[0].displayName != items[0].autoDetectedName, "the label is on")
        #expect(grab.appName == items[0].autoDetectedName)
        #expect(grab.identifier == items[0].uniqueIdentifier)
        #expect(grab.isUnnamed)
    }

    @Test("The A–Z sort, which writes an order, ignores labels: an app's items that share its name keep their order")
    func theSortIgnoresLabels() {
        let items = [item("Zulu", tagTitle: "Zulu", x: 1300), item("Alpha", tagTitle: "Alpha", x: 1340, instance: 1)]
        defer { ItemSiblingLabels.publish([], snapshot: nil, table: nil) }
        ItemSiblingLabels.publish(items, snapshot: nil, table: nil)
        #expect(items[1].displayName < items[0].displayName, "the labels alone would swap them")
        let sorted = MenuBarItemAlphabeticalOrder.sorted(items, groups: [], direction: .ascending)
        #expect(sorted.map(\.uniqueIdentifier) == items.map(\.uniqueIdentifier))
    }
}
