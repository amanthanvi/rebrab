//
//  ThawBarListingTests.swift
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

/// MB-SB-011: the Rebrab Bar's listing in two parts, through `ThawBarItems` with a seated world, as the Rebrab Bar and the Displays
/// preview read it. Hidden's part is what the bar always listed; the Visible part is the Visible items a click on the bar reaches now.
@MainActor
@Suite("Rebrab Bar's two-part listing", .serialized, .scratchDefaults)
struct ThawBarListingTests {
    private let fixture = ListingFixture(prefix: "ThawBarListingTests")
    private let suites = ScratchSuites(prefix: "ThawBarListing")
    private let appState: AppState
    private let display = CGMainDisplayID()

    init() {
        appState = AppState(defaultsStore: suites.store())
    }

    private var inputs: ThawBarVisiblePart.Inputs {
        ThawBarVisiblePart.Inputs(concealed: [], folded: [], notShown: [], overflowBounds: [], screens: [listingBar])
    }

    private func titles(_ items: [MenuBarItem]) -> [String] {
        items.map { $0.title ?? "" }
    }

    /// Hidden holds H; Visible holds A, B and F (folded by macOS, so Hidden's part appends it).
    private func seat() -> MenuBarItemManager {
        let manager = MenuBarItemManager(barSettling: BarSettling())
        manager.itemCache[.hidden] = [listingTile("h", x: 900)]
        manager.itemCache[.visible] = [listingTile("a", x: 100), listingTile("b", x: 140), listingTile("f", x: 180)]
        return manager
    }

    private func listing(
        _ manager: MenuBarItemManager, in section: MenuBarSection.Name = .hidden, folded: Set<String> = [],
        part: ThawBarVisiblePart.Inputs? = nil, folderMembers: [String]? = nil
    ) -> ThawBarListing {
        ThawBarItems.listing(
            in: section, folderMembers: folderMembers, itemManager: manager, switchedOff: [], replacedOriginals: [],
            overflowConcealed: folded, visiblePart: part
        )
    }

    private var foldedF: Set<String> {
        [listingTile("f", x: 180).canonicalIdentifier]
    }

    @Test("Without the Visible part the listing is today's: Hidden's items, then the folded Visible ones")
    func hiddenOnlyIsToday() {
        let manager = seat()
        let listed = listing(manager, folded: foldedF)
        #expect(titles(listed.hidden) == ["H", "F"])
        #expect(listed.visible.isEmpty)
        #expect(listed.all.map(\.uniqueIdentifier) == ThawBarItems.items(
            in: .hidden, itemManager: manager, switchedOff: [], replacedOriginals: [], overflowConcealed: foldedF
        ).map(\.uniqueIdentifier))
    }

    @Test("With the Visible part, Hidden's part follows it: the drawn Visible items, without the folded one")
    func visiblePartFollowsHidden() {
        let listed = listing(seat(), folded: foldedF, part: ThawBarVisiblePart.Inputs(
            concealed: [], folded: foldedF, notShown: [], overflowBounds: [], screens: [listingBar]
        ))
        #expect(titles(listed.hidden) == ["H", "F"])
        #expect(titles(listed.visible) == ["A", "B"])
        #expect(titles(listed.all) == ["H", "F", "A", "B"])
    }

    @Test("No item is listed twice, even when only the Hidden part knows an item is folded")
    func noItemIsListedTwice() {
        // The Visible part's own folded set is empty; Hidden's part still appends F, so the Visible part must leave it out.
        let listed = listing(seat(), folded: foldedF, part: inputs)
        let identifiers = listed.all.map(\.uniqueIdentifier)
        #expect(Set(identifiers).count == identifiers.count)
        #expect(titles(listed.visible) == ["A", "B"])
    }

    @Test("A folded item with an instance index above 0 is in exactly one part, and the two parts share no identifier")
    func aFoldedItemWithAnInstanceIndexIsInOnePart() {
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let twin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.twin"), title: "Twin", instanceIndex: 1),
            windowID: 77, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: 220, y: 0, width: 24, height: 24), title: "Twin", isOnScreen: true
        )
        manager.itemCache[.hidden] = [listingTile("h", x: 900)]
        manager.itemCache[.visible] = [listingTile("a", x: 100), twin]
        // Only Hidden's part is told it is folded; the Visible part must still leave it out.
        let listed = listing(manager, folded: [twin.canonicalIdentifier], part: inputs)
        #expect(listed.all.filter { $0.uniqueIdentifier == twin.uniqueIdentifier }.count == 1)
        #expect(Set(listed.hidden.map(\.uniqueIdentifier)).isDisjoint(with: Set(listed.visible.map(\.uniqueIdentifier))))
        #expect(titles(listed.hidden) == ["H", "Twin"])
        #expect(titles(listed.visible) == ["A"])
    }

    @Test("Always Hidden's bar and a folder list what they always did, whatever the Visible part is given")
    func otherBarsAreUnchanged() {
        let manager = seat()
        manager.itemCache[.alwaysHidden] = [listingTile("z", x: 950)]
        let always = listing(manager, in: .alwaysHidden, part: inputs)
        #expect(titles(always.hidden) == ["Z"])
        #expect(always.visible.isEmpty)
        let members = [listingTile("a", x: 100).uniqueIdentifier]
        let folder = listing(manager, in: .visible, part: inputs, folderMembers: members)
        #expect(titles(folder.hidden) == ["A"])
        #expect(folder.visible.isEmpty)
    }

    @Test("An item the record puts in Always Hidden never reaches the Visible part, with Always Hidden on or off")
    func alwaysHiddenItemsStayOut() throws {
        let controller = try fixture.controller(saved: ["alwaysHidden": ["com.g:G"]])
        appState.itemManager.itemCache = fixture.cache(["a", "b", "g"])
        for alwaysHiddenOn in [true, false] {
            let listed = RulesController.$override.withValue(.init(controller: controller)) {
                ThawBarItems.listing(
                    in: .hidden, itemManager: appState.itemManager, switchedOff: [], replacedOriginals: [],
                    allowsAlwaysHidden: alwaysHiddenOn, visiblePart: inputs
                )
            }
            #expect(!titles(listed.visible).contains("G"), "Always Hidden \(alwaysHiddenOn ? "on" : "off")")
            #expect(titles(listed.visible) == ["A", "B"])
            #expect(titles(listed.hidden) == (alwaysHiddenOn ? [] : ["G"]))
        }
    }

    @Test("Switched-off apps and replaced originals leave the Visible part as they leave Hidden's")
    func theSameFiltersApply() {
        let manager = seat()
        let listed = ThawBarItems.listing(
            in: .hidden, itemManager: manager, switchedOff: ["com.a"], replacedOriginals: [listingTile("b", x: 140).canonicalIdentifier],
            visiblePart: inputs
        )
        #expect(titles(listed.visible) == ["F"])
    }

    // MARK: The live wrapper

    private func presence(folded: Set<String> = [], listing named: Bool = true) -> NativeOverflowPresence {
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [display]) { _ in true }
        if named { presence.setFoldedForTesting(folded, on: display) }
        return presence
    }

    private func liveListing(
        presence: NativeOverflowPresence?, contents: ThawBarContents? = .hiddenAndVisible, on barDisplay: CGDirectDisplayID? = nil,
        settings: DisplaySettingsManager? = nil, isSettingsProcess: Bool = false
    ) -> ThawBarListing {
        ThawBarItems.items(
            in: .hidden, itemManager: appState.itemManager, menuBarManager: appState.menuBarManager,
            presence: presence, on: barDisplay ?? display, contents: contents, screens: [listingBar], displaySettings: settings,
            isSettingsProcess: isSettingsProcess
        )
    }

    private func appItem(_ bundle: String, _ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    private func seatLive() {
        appState.menuBarManager.sectionController = RecordingSectionController()
        var cache = MenuBarItemCache(displayID: display)
        cache[.hidden] = [listingTile("h", x: 900)]
        cache[.visible] = [listingTile("a", x: 100), listingTile("b", x: 140), listingTile("f", x: 180)]
        appState.itemManager.itemCache = cache
    }

    @Test("The live listing names the Visible part only for Hidden and Visible contents")
    func liveContentsDecideThePart() {
        seatLive()
        let named = presence(folded: [listingTile("f", x: 180).canonicalIdentifier])
        #expect(titles(liveListing(presence: named, contents: .hidden).visible).isEmpty)
        #expect(titles(liveListing(presence: named).hidden) == ["H", "F"])
        #expect(titles(liveListing(presence: named).visible) == ["A", "B"])
    }

    @Test("The Visible part waits while the fold listing is unknown or names only some of what is folded, and Hidden's part is unchanged")
    func liveWithholdsOnAnUntrustedListing() {
        seatLive()
        let f = listingTile("f", x: 180).canonicalIdentifier
        let unknown = presence(listing: false)
        #expect(liveListing(presence: unknown).visible.isEmpty)
        let unnamed = presence()
        unnamed.setFoldedForTesting([f], on: display, unnamed: 2)
        #expect(liveListing(presence: unnamed).visible.isEmpty)
        #expect(titles(liveListing(presence: unnamed).hidden) == ["H", "F"], "Hidden's part is today's in every case")
    }

    @Test("Where the engine answered that macOS's overflow doesn't show, nothing is folded and the part is not withheld")
    func noOverflowNoWithhold() {
        seatLive()
        let quiet = NativeOverflowPresence()
        quiet.refresh(displays: [display], state: { _ in .inactive })
        #expect(titles(liveListing(presence: quiet).visible) == ["A", "B", "F"])
    }

    @Test("A press's folded set, which covers every display, keeps an item folded elsewhere out of both parts here")
    func anotherDisplaysFoldedItemIsInNeitherPart() {
        seatLive()
        let elsewhere: CGDirectDisplayID = 424_242
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [display, elsewhere]) { _ in true }
        presence.setFoldedForTesting([listingTile("f", x: 180).canonicalIdentifier], on: elsewhere)
        presence.setFoldedForTesting([listingTile("b", x: 140).canonicalIdentifier], on: display)
        let listed = liveListing(presence: presence)
        #expect(titles(listed.hidden) == ["H", "B"], "Hidden's part appends what is folded on this bar's display")
        #expect(titles(listed.visible) == ["A"], "F is folded on the other display, where a click would be refused, so it is nowhere here")
    }

    // MARK: Withholding, per display (the review of #431)

    private let otherDisplay: CGDirectDisplayID = 424_242

    /// Two displays: the Bar's `display`, which the engine answers `bar` for, and `otherDisplay`, which it answers `other` for.
    private func twoDisplays(bar: NativeOverflow.State, other: NativeOverflow.State) -> NativeOverflowPresence {
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [display, otherDisplay], state: { $0 == display ? bar : other })
        return presence
    }

    @Test("The engine's `can't tell` for the Bar's display withholds the part; its `no overflow` answer lists it (R2)")
    func anUnknownAnswerWithholds() {
        seatLive()
        let unknown = NativeOverflowPresence()
        unknown.refresh(displays: [display], state: { _ in .unknown })
        #expect(liveListing(presence: unknown).visible.isEmpty, "no answer yet after a launch, a display change or an agent restart")
        let quiet = NativeOverflowPresence()
        quiet.refresh(displays: [display], state: { _ in .inactive })
        #expect(titles(liveListing(presence: quiet).visible) == ["A", "B", "F"], "the engine says nothing is folded")
    }

    @Test("Only the settings process, told so by its role, lists without answers; the app waits for one")
    func onlyTheSettingsProcessListsWithoutAnswers() {
        seatLive()
        let neverRefreshed = NativeOverflowPresence()
        #expect(neverRefreshed.answers.isEmpty)
        #expect(titles(liveListing(presence: neverRefreshed, isSettingsProcess: true).visible) == ["A", "B", "F"])
        #expect(liveListing(presence: neverRefreshed).visible.isEmpty, "in the app a missing answer reads as 'can't tell'")
    }

    @Test("A Bar on a display missing from the answers waits, though other displays answered")
    func aMissingAnswerWithholds() {
        seatLive()
        let others = NativeOverflowPresence()
        others.refresh(displays: [otherDisplay], state: { _ in .inactive })
        #expect(liveListing(presence: others).visible.isEmpty)
        #expect(!liveListing(presence: others, isSettingsProcess: true).visible.isEmpty, "the settings process lists without answers")
    }

    @Test("With no answer for the display the item frames come from, the part waits, though the Bar's own display said `no overflow`")
    func theCacheDisplayHasNoAnswer() {
        var cache = MenuBarItemCache(displayID: otherDisplay)
        cache[.hidden] = [listingTile("h", x: 900)]
        cache[.visible] = [listingTile("a", x: 100), listingTile("x", x: 300)]
        appState.itemManager.itemCache = cache
        appState.menuBarManager.sectionController = RecordingSectionController()
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [display], state: { _ in .inactive })
        #expect(liveListing(presence: presence).visible.isEmpty, "a press re-reads the frame and clicks on that display")
        presence.refresh(displays: [display, otherDisplay], state: { _ in .inactive })
        #expect(titles(liveListing(presence: presence).visible) == ["A", "X"], "once it answers")
    }

    @Test("A connected neighbour answering `can't tell` withholds, though the Bar's display and the cache's answered `no overflow`")
    func aNeighbourCantTell() {
        seatLive()
        let presence = twoDisplays(bar: .inactive, other: .unknown)
        #expect(presence.displayIDs.isEmpty, "a display that can't tell is not one where overflow shows")
        #expect(liveListing(presence: presence).visible.isEmpty)
    }

    @Test("In the settings process a display change leaves the answers alone, so its preview keeps listing the candidates")
    func aDisplayChangeInTheSettingsProcessKeepsListing() {
        seatLive()
        let presence = NativeOverflowPresence()
        presence.didChangeScreens(displays: [display, otherDisplay], isSettingsProcess: true)
        #expect(presence.answers.isEmpty)
        #expect(titles(liveListing(presence: presence, isSettingsProcess: true).visible) == ["A", "B", "F"])
    }

    @Test("A display change makes every answer, and a newly connected display's, `can't tell` until a fresh answer comes")
    func aDisplayChangeInvalidatesTheAnswers() {
        seatLive()
        let presence = NativeOverflowPresence()
        presence.refresh(displays: [display], state: { _ in .inactive })
        #expect(titles(liveListing(presence: presence).visible) == ["A", "B", "F"])
        presence.didChangeScreens(displays: [display, otherDisplay], isSettingsProcess: false)
        #expect(presence.answers[display] == .unknown, "an answer given before the change no longer holds")
        #expect(presence.answers[otherDisplay] == .unknown, "a display connected by the change has none yet")
        #expect(liveListing(presence: presence).visible.isEmpty)
        presence.refresh(displays: [display, otherDisplay], state: { _ in .inactive })
        #expect(titles(liveListing(presence: presence).visible) == ["A", "B", "F"])
    }

    @Test("A display where overflow shows and whose listing is still pending withholds the part, though the Bar's display is quiet (R4)")
    func aPendingDisplayBesideAQuietBarWithholds() {
        seatLive()
        let presence = twoDisplays(bar: .inactive, other: .active(controls: []))
        presence.setIsListingForTesting(true)
        #expect(presence.isListingPending(on: otherDisplay))
        #expect(!presence.isListingPending(on: display))
        #expect(liveListing(presence: presence).visible.isEmpty, "a press from this bar can land on the other display's overflow")
        presence.setIsListingForTesting(false)
        presence.setFoldedForTesting(["com.elsewhere:Folded"], on: otherDisplay)
        #expect(titles(liveListing(presence: presence).visible) == ["A", "B", "F"], "once it is named, the part lists")
    }

    @Test("A display whose fold listing failed or names only some of what is folded withholds the part too (R4)")
    func anUntrustedDisplayBesideAQuietBarWithholds() {
        seatLive()
        let failed = twoDisplays(bar: .inactive, other: .active(controls: []))
        failed.setListingForTesting(.unavailable(stale: [:], failures: 1, unnamed: 0), on: otherDisplay)
        #expect(failed.isListingUnknown(on: otherDisplay))
        #expect(liveListing(presence: failed).visible.isEmpty)
        let unnamed = twoDisplays(bar: .inactive, other: .active(controls: []))
        unnamed.setFoldedForTesting(["com.elsewhere:Folded"], on: otherDisplay, unnamed: 1)
        #expect(liveListing(presence: unnamed).visible.isEmpty)
    }

    @Test("An item over another display's » doesn't enter the Visible part of a Bar opened on this display (R3)")
    func geometryIsReadAgainstTheDisplayTheCacheDescribes() {
        // The cache describes `otherDisplay` (its frames are that bar's); the Bar opens on `display`, whose » is elsewhere.
        var cache = MenuBarItemCache(displayID: otherDisplay)
        cache[.hidden] = [listingTile("h", x: 900)]
        cache[.visible] = [listingTile("a", x: 100), listingTile("x", x: 300)]
        appState.itemManager.itemCache = cache
        appState.menuBarManager.sectionController = RecordingSectionController()
        let chevron = CGRect(x: 300, y: 0, width: 20, height: 24)
        let presence = twoDisplays(bar: .inactive, other: .active(controls: [chevron]))
        presence.setFoldedForTesting(["com.elsewhere:Folded"], on: otherDisplay)
        let listed = liveListing(presence: presence)
        #expect(titles(listed.visible) == ["A"], "X lies on the other display's », so macOS is not drawing it")
    }

    @Test("Every answered display's overflow controls are compared in one coordinate space, whichever display the Bar opens on")
    func controlsFromEveryAnsweredDisplay() {
        #expect(ThawBarItems.overflowControlBounds(presence: nil, barDisplay: nil, cacheDisplay: nil).isEmpty)
        let presence = twoDisplays(bar: .active(controls: [CGRect(x: 1, y: 0, width: 2, height: 3)]), other: .active(controls: [CGRect(x: 4, y: 0, width: 5, height: 6)]))
        let bounds = ThawBarItems.overflowControlBounds(presence: presence, barDisplay: nil, cacheDisplay: nil)
        #expect(Set(bounds.map { $0.minX }) == Set<CGFloat>([1, 4]), "both displays' controls")
    }

    // MARK: Which contents a display chose

    private func settings(_ configuration: DisplayThawBarConfiguration) throws -> DisplaySettingsManager {
        let uuid = try #require(Bridging.getDisplayUUIDString(for: display))
        try Defaults.set(JSONEncoder().encode([uuid: configuration]), forKey: .displayThawBarConfigurations)
        return DisplaySettingsManager()
    }

    @Test("A display's own choice decides what the live Bar lists, and a forced open on a display whose Bar is off lists Hidden only")
    func theDisplaysChoiceDecides() throws {
        seatLive()
        let named = presence(folded: [listingTile("f", x: 180).canonicalIdentifier])
        let chosen = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(true).withThawBarContents(.hiddenAndVisible)
        let both = try settings(chosen)
        #expect(ThawBarItems.contentsChosen(for: display, settings: both) == .hiddenAndVisible)
        #expect(titles(liveListing(presence: named, contents: nil, settings: both).visible) == ["A", "B"])
        let forced = try settings(chosen.withUseThawBar(false))
        #expect(ThawBarItems.contentsChosen(for: display, settings: forced) == .hidden, "the Bar is off here: the pointer shortcut opened this one")
        let forcedListing = liveListing(presence: named, contents: nil, settings: forced)
        #expect(forcedListing.visible.isEmpty)
        #expect(titles(forcedListing.hidden) == ["H", "F"], "Hidden's part is today's")
        let hiddenOnly = try settings(chosen.withThawBarContents(.hidden))
        #expect(liveListing(presence: named, contents: nil, settings: hiddenOnly).visible.isEmpty)
        #expect(ThawBarItems.contentsChosen(for: nil, settings: both) == .hidden)
        #expect(ThawBarItems.contentsChosen(for: display, settings: nil) == .hidden)
    }

    @Test("The Displays preview in the settings process, whose engine is inert and whose presence was never refreshed, lists the candidates")
    func thePreviewInTheSettingsProcessListsCandidates() {
        // No section controller is seated: the app state's default is the inert one the settings process runs with.
        var cache = MenuBarItemCache(displayID: display)
        cache[.hidden] = [listingTile("h", x: 900)]
        cache[.visible] = [listingTile("a", x: 100), listingTile("b", x: 140)]
        appState.itemManager.itemCache = cache
        #expect(appState.nativeOverflowPresence.answers.isEmpty)
        for scope in [display, nil] {
            let listed = ThawBarPreview.listing(
                in: .hidden, itemManager: appState.itemManager, appState: appState, contents: .hiddenAndVisible, on: scope,
                screens: [listingBar], isSettingsProcess: true
            )
            #expect(titles(listed.visible) == ["A", "B"], "scope \(String(describing: scope))")
        }
        let inTheApp = ThawBarPreview.listing(
            in: .hidden, itemManager: appState.itemManager, appState: appState, contents: .hiddenAndVisible, on: display,
            screens: [listingBar], isSettingsProcess: false
        )
        #expect(inTheApp.visible.isEmpty, "an in-process preview has the app's presence, which waits for an answer")
    }

    @Test("The live Bar reads the display's contents choice from the app state's own settings")
    func theLiveBarReadsItsSettings() throws {
        let uuid = try #require(Bridging.getDisplayUUIDString(for: display))
        let live = AppState(defaultsStore: suites.store())
        // The app state's own settings hold the choice; the call below names neither contents nor settings.
        live.settings.displaySettings.updateConfiguration(forDisplayUUID: uuid) {
            $0.withUseThawBar(true).withThawBarContents(.hiddenAndVisible)
        }
        live.menuBarManager.sectionController = RecordingSectionController()
        var cache = MenuBarItemCache(displayID: display)
        cache[.hidden] = [listingTile("h", x: 900)]
        cache[.visible] = [listingTile("a", x: 100), listingTile("b", x: 140)]
        live.itemManager.itemCache = cache
        live.nativeOverflowPresence.refresh(displays: [display], state: { _ in .inactive })
        #expect(live.settings.displaySettings.configuration(for: display).thawBarContents == .hiddenAndVisible, "the choice loaded")
        #expect(live.menuBarManager.appState == nil, "the manager has no app state, so only the app state given can speak")
        let listed = ThawBarItems.items(in: .hidden, itemManager: live.itemManager, appState: live, on: display)
        #expect(titles(listed.hidden) == ["H"])
        #expect(titles(listed.visible) == ["A", "B"], "the choice is the display's own, read from the app state's settings")
    }

    @Test("The overflow controls of the Bar's display and of the display the cache describes are both probed")
    func bothDisplaysAreProbed() {
        let probed = ThawBarItems.overflowControlBounds(
            presence: nil, barDisplay: display, cacheDisplay: otherDisplay,
            probe: { [CGRect(x: CGFloat($0 == display ? 10 : 20), y: 0, width: 4, height: 4)] }
        )
        #expect(Set(probed.map { $0.minX }) == Set<CGFloat>([10, 20]))
    }

    @Test("A locked Hidden lists neither part; a locked Always Hidden screens an app's unassigned item and keeps its Visible one")
    func theRevealLockStillGuardsBothParts() async throws {
        let defaults = try RevealLockFixture.defaults()
        let script = RevealLockScript(), clock = RevealLockClock()
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden, .alwaysHidden])
        appState.menuBarManager.sectionController = RecordingSectionController()
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        let visible = appItem("com.split", "V", x: 100), buried = appItem("com.split", "A", x: 140), loose = appItem("com.split", "U", x: 180)
        var cache = MenuBarItemCache(displayID: display)
        cache[.visible] = [visible, loose]
        cache[.alwaysHidden] = [buried]
        appState.itemManager.itemCache = cache
        RevealLockFixture.assign([visible.uniqueIdentifier: .visible, buried.uniqueIdentifier: .alwaysHidden], in: defaults)
        // A listing that names something macOS folded, so the Visible part isn't waiting on it.
        let named = presence(folded: ["com.elsewhere:Folded"])
        #expect(liveListing(presence: named).all.isEmpty, "Hidden is locked: nothing, the Visible part included")
        #expect(await gate.unlocking([.hidden], origin: .request))
        let listed = liveListing(presence: named)
        #expect(!listed.visible.contains { $0.uniqueIdentifier == loose.uniqueIdentifier }, "unassigned, and its app has an item in a locked section")
        #expect(listed.visible.contains { $0.uniqueIdentifier == visible.uniqueIdentifier }, "assigned to Visible, which no lock covers")

        let folded = presence(folded: [visible.canonicalIdentifier, loose.canonicalIdentifier])
        let moved = liveListing(presence: folded)
        #expect(moved.hidden.map(\.uniqueIdentifier) == [visible.uniqueIdentifier], "the unassigned sibling stays screened behind the divider")
        #expect(moved.visible.isEmpty, "the folded tile appears only once")
        #expect(appState.itemManager.itemCache[.visible].map(\.uniqueIdentifier) == [visible.uniqueIdentifier, loose.uniqueIdentifier])
        gate.relock()
        #expect(liveListing(presence: folded).all.isEmpty, "a relock also removes the folded tile")
    }
}
