//
//  UnderTheNotchPresenceTests.swift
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

/// What NS-SURF-019's page reads from `NativeOverflowPresence` (plan §1): the engine's three-valued answer as observable
/// state with a revision, and the page's own read, which lists through the real `listingInputs` even when no display's
/// overflow shows, so "nothing folded" needs a read that started after the page asked.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct UnderTheNotchPresenceTests {
    @MainActor
    final class Counter {
        var value = 0
    }

    private let chevron = CGRect(x: 995, y: 1, width: 18, height: 30)
    private let table = PositionTable(raw: ["module:Clock": .real(0), "status:com.example.b::B": .real(900)])

    /// B folded left of macOS's », and the Clock.
    private func foldedBar() -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
    }

    /// Nothing folded: no », B drawn.
    private func roomyBar() -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 1),
        ])
    }

    private func item() -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.b"), title: "B", instanceIndex: 0),
            windowID: 980, ownerPID: 100, sourcePID: 21,
            bounds: CGRect(x: 980, y: 0, width: 32, height: 24), title: "B", isOnScreen: true
        )
    }

    private func mainDisplay() throws -> CGDirectDisplayID {
        let main = CGMainDisplayID()
        try #require(CGDisplayBounds(main).contains(CGPoint(x: 864, y: 1)), "the main display holds the bar's middle")
        return main
    }

    static func store(in directory: URL) -> MechanismPositionStore {
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        return MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
    }

    private func withStore(_ body: (MechanismPositionStore) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "UnderTheNotchPresenceTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(Self.store(in: directory))
    }

    private func settle(_ presence: NativeOverflowPresence) async {
        for _ in 0 ..< 200 where presence.isListing {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: The answer

    @Test("The answer is kept per display as written, with a revision bumped on every refresh")
    func theAnswerIsObservable() throws {
        let main = try mainDisplay()
        let presence = NativeOverflowPresence()
        #expect(presence.answer(on: main) == nil, "before the first refresh")
        #expect(presence.answer(on: nil) == nil)
        let start = presence.revision
        presence.refresh(displays: [main]) { _ in .unknown }
        #expect(presence.answer(on: main) == .unknown)
        #expect(presence.revision == start + 1)
        #expect(!presence.isPresent(on: main), "unknown isn't present")
        presence.refresh(displays: [main]) { _ in .inactive }
        #expect(presence.answer(on: main) == .inactive)
        presence.refresh(displays: [main]) { _ in .active(controls: []) }
        #expect(presence.answer(on: main)?.isActive == true)
        #expect(presence.isPresent(on: main))
        #expect(presence.revision == start + 3)
    }

    @Test("The controller's answer: an inert controller is unknown, another controller's yes or no is kept")
    func theControllersAnswer() throws {
        let main = try mainDisplay()
        #expect(NativeOverflowPresence.answer(of: InertSectionController(), on: main) == .unknown)
        #expect(NativeOverflowPresence.answer(of: RecordingSectionController(), on: main) == .inactive)
    }

    // MARK: The page's own read

    @Test("The page's read lists with no display active, through the real listingInputs, once; and it's current evidence")
    func theReadListsWhateverTheAnswer() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .inactive }
            let reads = Counter()
            let bar = roomyBar()
            let table = table
            await NativeOverflowSignals.$listingInputs.withValue({ _ in
                reads.value += 1
                return (bar, table)
            }) {
                let before = presence.revision
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                #expect(asked > before, "the request bumps the revision, so nothing from before it counts")
                #expect(!presence.hasCurrentRead(of: main, since: asked), "not yet read")
                await settle(presence)
                #expect(reads.value == 1, "one page-initiated read")
                #expect(presence.hasCurrentRead(of: main, since: asked))
                #expect(!presence.hasFailedRead(of: main, since: asked))
                #expect(presence.matches(on: main).isEmpty, "nothing folded")
            }
        }
    }

    @Test("A cached inactive answer doesn't hide what the page's read finds folded")
    func aFoldUnderAnInactiveAnswer() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .inactive }
            let bar = foldedBar()
            let table = table
            await NativeOverflowSignals.$listingInputs.withValue({ _ in (bar, table) }) {
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                await settle(presence)
                #expect(presence.hasCurrentRead(of: main, since: asked))
                #expect(presence.folded(on: main) == [item().canonicalIdentifier])
                #expect(presence.keyedMatches(on: main).count == 1)
            }
        }
    }

    @Test("A read that couldn't read is a failure since the page asked, and never current evidence")
    func aFailedRead() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .inactive }
            await NativeOverflowSignals.$listingInputs.withValue({ _ in nil }) {
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                await settle(presence)
                #expect(presence.hasFailedRead(of: main, since: asked))
                #expect(!presence.hasCurrentRead(of: main, since: asked))
            }
        }
    }

    @Test("A listing that started before the page asked isn't its evidence; the page's, queued after it, is")
    func anEarlierListingIsNotEvidence() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .active(controls: []) }
            let gate = Counter()
            let reads = Counter()
            let bar = roomyBar()
            let table = table
            await NativeOverflowSignals.$listingInputs.withValue({ _ in
                reads.value += 1
                while gate.value == 0 { try? await Task.sleep(for: .milliseconds(5)) }
                return (bar, table)
            }) {
                presence.list([item()], store: store)
                // The answer goes inactive while that listing reads, then the page asks.
                presence.refresh(displays: [main]) { _ in .inactive }
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                gate.value = 1
                for _ in 0 ..< 200 where reads.value < 2 {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                await settle(presence)
                #expect(reads.value == 2, "the page's request ran after the one in flight")
                #expect(presence.hasCurrentRead(of: main, since: asked), "the queued listing covered the main display")
            }
        }
    }

    @Test("A read that doesn't cover the display isn't evidence for it")
    func aReadThatDoesntCover() async throws {
        try await withStore { store in
            let elsewhere: CGDirectDisplayID = 0x7FFF_0001
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [elsewhere]) { _ in .inactive }
            let bar = roomyBar()
            let table = table
            await NativeOverflowSignals.$listingInputs.withValue({ _ in (bar, table) }) {
                let asked = presence.listNow(covering: elsewhere, items: [item()], store: store)
                await settle(presence)
                #expect(!presence.hasCurrentRead(of: elsewhere, since: asked))
                #expect(!presence.hasFailedRead(of: elsewhere, since: asked))
                #expect(presence.read(on: elsewhere, since: asked)?.covered == false, "read, but not of that display")
            }
        }
    }

    // MARK: Evidence per display (round 1, item 1)

    /// A display no test's bar covers: CGDisplayBounds of an unknown display is empty.
    private let other: CGDirectDisplayID = 0x7FFF_0002

    @Test("A failed listing made for another display fails that display only: the main display's read stays current")
    func aFailureElsewhereLeavesMain() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main, other]) { $0 == self.other ? .active(controls: []) : .inactive }
            let bar = roomyBar()
            let table = table
            let asked = await NativeOverflowSignals.$listingInputs.withValue({ _ in (bar, table) }) {
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                await settle(presence)
                return asked
            }
            #expect(presence.hasCurrentRead(of: main, since: asked))
            #expect(presence.read(on: other, since: asked)?.covered == false, "made for the other display too, not read there")
            // A listing made for the other display alone fails.
            presence.stopCovering(main)
            await NativeOverflowSignals.$listingInputs.withValue({ _ in nil }) {
                presence.list([item()], store: store)
                await settle(presence)
            }
            #expect(presence.hasFailedRead(of: other, since: asked))
            #expect(!presence.hasFailedRead(of: main, since: asked), "not made for the main display")
            #expect(presence.hasCurrentRead(of: main, since: asked))
        }
    }

    @Test("A covered display keeps its listing and evidence through a refresh that calls it inactive; once uncovered, not")
    func coveringKeepsTheEvidence() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .inactive }
            let bar = foldedBar()
            let table = table
            let asked = await NativeOverflowSignals.$listingInputs.withValue({ _ in (bar, table) }) {
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                await settle(presence)
                return asked
            }
            #expect(presence.read(on: main, since: asked)?.matches.count == 1)
            presence.refresh(displays: [main]) { _ in .inactive }
            #expect(presence.read(on: main, since: asked)?.matches.count == 1, "still covered: kept")
            #expect(presence.folded(on: main).count == 1)
            presence.stopCovering(main)
            presence.refresh(displays: [main]) { _ in .inactive }
            #expect(presence.read(on: main, since: asked) == nil, "uncovered and inactive: dropped")
            #expect(presence.listings[main] == nil)
        }
    }

    @Test("A display change, a stand-down or a MenuBarAgent restart drops every display's evidence with the listings")
    func invalidateDropsTheEvidence() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .inactive }
            let bar = roomyBar()
            let table = table
            let asked = await NativeOverflowSignals.$listingInputs.withValue({ _ in (bar, table) }) {
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                await settle(presence)
                return asked
            }
            #expect(presence.hasCurrentRead(of: main, since: asked))
            presence.invalidate()
            #expect(presence.readEvidence.isEmpty)
            #expect(!presence.hasCurrentRead(of: main, since: asked))
        }
    }

    @Test("A failed listing after a current one with unnamed folds keeps their count, with the kept matches")
    func aFailureKeepsTheUnnamedCount() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .active(controls: []) }
            presence.setFoldedForTesting(["com.example.b:B"], on: main, unnamed: 2)
            await NativeOverflowSignals.$listingInputs.withValue({ _ in nil }) {
                let asked = presence.listNow(covering: main, items: [item()], store: store)
                await settle(presence)
                #expect(presence.listings[main] == .unavailable(stale: [
                    "com.example.b:B": .key(ItemKey("status:com.example.b:B")),
                ], failures: 1, unnamed: 2))
                #expect(presence.read(on: main, since: asked)?.unnamed == 2)
                #expect(presence.read(on: main, since: asked)?.failed == true)
            }
        }
    }

    @Test("Without a request, a listing with no active display still lists nothing, as before")
    func noRequestNoListing() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .inactive }
            let reads = Counter()
            let bar = roomyBar()
            let table = table
            NativeOverflowSignals.$listingInputs.withValue({ _ in
                reads.value += 1
                return (bar, table)
            }) {
                #expect(presence.list([item()], store: store) == nil)
            }
            #expect(reads.value == 0)
        }
    }

    @Test("Kept matches show until the third failed listing, then not, and the page's read counts as one")
    func staleUntilTheLimit() async throws {
        let main = try mainDisplay()
        try await withStore { store in
            let presence = NativeOverflowPresence()
            presence.refresh(displays: [main]) { _ in .active(controls: []) }
            presence.setFoldedForTesting(["com.example.b:B"], on: main)
            await NativeOverflowSignals.$listingInputs.withValue({ _ in nil }) {
                for failure in 1 ... NativeOverflowPresence.staleLimit {
                    presence.listNow(covering: main, items: [item()], store: store)
                    await settle(presence)
                    let kept = presence.matches(on: main)
                    #expect(kept.isEmpty == (failure == NativeOverflowPresence.staleLimit), "after failure \(failure)")
                    #expect(presence.keyedMatches(on: main).isEmpty, "never current")
                }
            }
        }
    }
}
