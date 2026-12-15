//
//  RefusalRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 2.7: a Layout refusal that names an item, an app or a group carries what it names, so one posted
/// while it was open names nothing of it once a relock covers it, as Layout shows it and as it's announced, however long
/// it stays up. Nothing is drawn.
@MainActor
@Suite("Reveal lock: refusals that name something", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RefusalRevealLockTests {
    private static let pal = RevealLockListsWorld.item(app: "Pal", "Pal")
    private static let palLoose = RevealLockListsWorld.item(app: "Pal", "PalLoose")
    private static let sol = RevealLockListsWorld.item(app: "Sol", "Sol")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")

    /// Hidden locked and granted, with Pal and Sol assigned to it and Pal's other item to Visible.
    private func world() throws -> RevealLockListsWorld {
        let lists = try RevealLockListsWorld()
        lists.name([Self.pal, Self.palLoose, Self.sol, Self.other])
        lists.assign([Self.pal.uniqueIdentifier: .hidden, Self.sol.uniqueIdentifier: .hidden, Self.palLoose.uniqueIdentifier: .visible])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        return lists
    }

    /// What Layout shows of refusal now: its title and message.
    private func shown(_ refusal: LayoutBarFeedbackCenter.Refusal, _ lists: RevealLockListsWorld) -> String {
        let shown = lists.gate.screenedRefusal(refusal)
        return "\(shown.title) \(shown.message)"
    }

    @Test("An item's refusal names it while it's open, and nothing once a relock covers it")
    func itemRefusals() throws {
        let lists = try world()
        let outOfRoom = try #require(OutOfRoomWarning.movableToHidden([Self.pal], record: [:], live: []) { _ in false }.refusals.first)
        let selection = try #require(LayoutSelectionModel.refusal(for: .refused(.notMovable(Self.pal.uniqueIdentifier, .visible)), section: .visible) { _ in "Pal" })
        #expect([outOfRoom, selection].allSatisfy { shown($0, lists).contains("Pal") })

        lists.gate.relockAndHide(because: "a test relocks")
        for refusal in [outOfRoom, selection] {
            #expect(!shown(refusal, lists).contains("Pal"), "\(refusal.title)")
        }
    }

    @Test("Move to Hidden's refusal names its item and app while open, and neither once the app has an item behind the lock")
    func appRefusal() throws {
        let lists = try world()
        let drawn = RevealLockListsWorld.item(app: "Pal", "Drawn")
        let record: [String: MenuBarSectionName] = [drawn.canonicalIdentifier: .visible, Self.palLoose.canonicalIdentifier: .visible]
        let refusal = try #require(OutOfRoomWarning.movableToHidden([Self.palLoose], record: record, live: [Self.palLoose, drawn]) { _ in true }.refusals.first)
        #expect(shown(refusal, lists).contains("PalLoose"))

        lists.gate.relockAndHide(because: "a test relocks")
        let screened = shown(refusal, lists)
        #expect(!screened.contains("Pal") && screened.contains(LayoutBarFeedbackCenter.hidesWithItsAppScreened), "\(screened)")
    }

    @Test("A group's refusal names it while its members are open, and nothing of them once one is behind the lock")
    func groupRefusal() throws {
        let lists = try world()
        lists.world.seat([Self.pal, Self.sol], in: .hidden)
        lists.world.seat([Self.other], in: .visible)
        lists.installLive([(Self.pal.uniqueIdentifier, .hidden), (Self.sol.uniqueIdentifier, .hidden), (Self.other.uniqueIdentifier, .visible)])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.pal, Self.sol]))
        let navigation = LayoutGroupNavigation(selection: LayoutSelectionModel { _ in }, appState: lists.appState)
        #expect(!navigation.add([Self.other.uniqueIdentifier], to: group))
        let open = try #require(lists.appState.layoutFeedback.displayedRefusal(using: lists.gate)?.title)

        lists.gate.relockAndHide(because: "a test relocks")
        let title = try #require(lists.appState.layoutFeedback.displayedRefusal(using: lists.gate)?.title)
        #expect(title != open && !title.contains("Pal") && !title.contains("Sol"), "\(open) became \(title)")
        #expect(title == LayoutBarFeedbackCenter.screenedGroupTitle, "it doesn't blame the lock for a refusal it didn't cause")
    }

    @Test("A blocked group move's reason names a member while it's open, and the screened message names none")
    func blockedGroupMessage() throws {
        let lists = try world()
        let refusal = LayoutBarFeedbackCenter.blockedGroupMove(groupName: "Group", section: .alwaysHidden, refusal: .protectedMember(item: Self.pal))
            .naming(group: [Self.pal, Self.sol])
        #expect(shown(refusal, lists).contains("Pal"))
        lists.gate.relockAndHide(because: "a test relocks")
        #expect(!shown(refusal, lists).contains("Pal"), "\(shown(refusal, lists))")
        for reason in [GroupMoveRefusal.lockedSection, .layoutUnreadable] {
            let plain = LayoutBarFeedbackCenter.blockedGroupMove(groupName: "Group", section: .alwaysHidden, refusal: reason).naming(group: [Self.pal])
            #expect(shown(plain, lists) == "\(plain.title) \(plain.message)", "it names nothing, so a relock leaves it as it is")
        }
    }

    @Test("A missed drop's refusal names its item while it's open, and nothing once it's locked")
    func missedDrop() async throws {
        let lists = try world()
        let drawn = { (item: MenuBarItem, x: CGFloat) in
            MenuBarItem(tag: item.tag, windowID: 0, ownerPID: 999_995, sourcePID: 999_995, bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: item.title, isOnScreen: true)
        }
        let pal = drawn(Self.pal, 100), sol = drawn(Self.sol, 130), other = drawn(Self.other, 160)
        await ReorderDropOutcome.reportFailure(of: pal, to: .rightOfItem(other), appState: lists.appState, log: DiagLog(category: "RefusalRevealLockTests")) { _ in
            [pal, sol, other]
        }
        try #require(lists.appState.layoutFeedback.displayedRefusal(using: lists.gate)?.title.contains("Pal") == true)
        lists.gate.relockAndHide(because: "a test relocks")
        #expect(lists.appState.layoutFeedback.displayedRefusal(using: lists.gate)?.title.contains("Pal") == false)
    }

    @Test("A menu move's failure names its item in Layout's notice while it's open, and nothing once a relock covers it")
    func menuMoveFailure() throws {
        let lists = try world()
        MenuBarSearchItemActions.$resultsForTesting.withValue(MenuBarSearchItemActions.MoveResultRecord()) {
            MenuBarSearchItemActions.showMoveResult(for: Self.pal, to: .visible, committed: false, appState: lists.appState)
        }
        try #require(lists.appState.layoutFeedback.displayedRefusal(using: lists.gate)?.title.contains("Pal") == true)
        lists.gate.relockAndHide(because: "a test relocks")
        #expect(lists.appState.layoutFeedback.displayedRefusal(using: lists.gate)?.title.contains("Pal") == false)
    }

    @Test("A menu move's HUD names nothing of an item the lock screens as it posts, a move into a locked section included")
    func menuMoveHUDIsScreened() throws {
        let lists = try world()
        lists.installLive([(Self.pal.uniqueIdentifier, .hidden), (Self.other.uniqueIdentifier, .visible)])
        lists.gate.relockAndHide(because: "a test relocks")
        let record = MenuBarSearchItemActions.MoveResultRecord()
        MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            // Moved into Hidden, didn't stay in Visible, couldn't move: each arm of the message.
            for (section, committed) in [(MenuBarSection.Name.hidden, true), (.visible, true), (.visible, false)] {
                MenuBarSearchItemActions.showMoveResult(for: Self.pal, to: section, committed: committed, appState: lists.appState)
            }
            MenuBarSearchItemActions.showMoveResult(for: Self.other, to: .visible, committed: true, appState: lists.appState)
        }
        let texts = record.shown.map(\.text)
        #expect(record.shown.map(\.isFailure) == [false, true, true, false], "\(texts)")
        #expect(texts.prefix(3).allSatisfy { !$0.contains("Pal") }, "\(texts)")
        #expect(texts.last?.contains("Other") == true, "an item the lock doesn't cover is still named")
    }

    @Test("A refusal posted after a relock is announced naming nothing it covers")
    func announcementIsScreened() throws {
        let lists = try world()
        let feedback = LayoutBarFeedbackCenter()
        let relay = UnnamedItemRefusalRelay(feedback: feedback, center: NotificationCenter()) { lists.gate }
        var announced: [String] = []
        feedback.announce = { text, _ in announced.append(text) }
        lists.gate.relockAndHide(because: "a test relocks")
        feedback.post(LayoutBarFeedbackCenter.itemNotMovable(itemName: "Pal").naming(items: [Self.pal.uniqueIdentifier]))
        #expect(announced.count == 1 && !announced[0].contains("Pal"), "\(announced)")
        withExtendedLifetime(relay) {}
    }
}
