//
//  ItemClickModifiersTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

/// QS-005: search's ⌥ variants put ⌥ on the click's own events and nothing else, every other click is as before, and a
/// click with modifiers is a real click or nothing.
@MainActor
@Suite
struct ItemClickModifiersTests {
    private let item: MenuBarItem = {
        let namespace = MenuBarItemTag.Namespace.string("com.example.x")
        let windowID = MenuBarItemAXProvider.syntheticWindowID(namespace: namespace, title: "X", instanceIndex: 0)
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: "X", windowID: windowID, instanceIndex: 0),
            windowID: windowID, ownerPID: 30, sourcePID: 30,
            bounds: CGRect(x: 900, y: 0, width: 32, height: 24), title: "X", isOnScreen: true
        )
    }()

    private let point = CGPoint(x: 916, y: 12)

    private func events(_ button: CGMouseButton, _ modifiers: ItemClickModifiers?) throws -> [CGEvent] {
        // The pair the click path posts (postClickEvents builds it this way).
        let source = try #require(CGEventSource(stateID: .hidSystemState))
        let pair = if let modifiers {
            try CGEvent.menuBarItemClick(on: item, at: point, button: button, modifiers: modifiers, source: source)
        } else {
            try CGEvent.menuBarItemClick(on: item, at: point, button: button, source: source)
        }
        return [pair.down, pair.up]
    }

    /// Everything a posted click carries but its user data, which is unique to each event.
    private func fields(_ event: CGEvent) -> [String] {
        [
            "\(event.type.rawValue)", "\(event.flags.rawValue)", "\(event.location)",
            "\(event.getIntegerValueField(.mouseEventButtonNumber))", "\(event.getIntegerValueField(.mouseEventClickState))",
            "\(event.getIntegerValueField(.mouseEventWindowUnderMousePointer))",
            "\(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))",
            "\(event.getIntegerValueField(CGEventField(rawValue: 0x33)!))", // swiftlint:disable:this force_unwrapping
        ]
    }

    @Test("Without modifiers, every caller's click is as before: no flags, and the same events as an explicit empty set")
    func theEmptySetIsTodaysClick() throws {
        #expect(ItemClickModifiers().eventFlags.isEmpty)
        for button: CGMouseButton in [.left, .right] {
            let plain = try events(button, nil)
            let empty = try events(button, [])
            #expect(plain.allSatisfy { $0.flags.isEmpty })
            #expect(plain.map(fields) == empty.map(fields))
            #expect(plain.map(\.type) == [MenuBarItemEventType.pair(for: button).down.cgEventType, MenuBarItemEventType.pair(for: button).up.cgEventType])
            #expect(plain.allSatisfy { $0.getIntegerValueField(.mouseEventWindowUnderMousePointer) == Int64(item.windowID) })
        }
    }

    @Test("Whatever the user is holding, a click carries exactly its own modifiers: none, or ⌥ alone")
    func heldKeysNeverRideAlong() throws {
        for modifiers: ItemClickModifiers in [[], .option] {
            let event = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left))
            event.flags = [.maskShift, .maskCommand, .maskControl, .maskAlternate]
            event.setClickFlags(for: modifiers)
            #expect(event.flags == modifiers.eventFlags)
        }
    }

    @Test("⌥ rides on the mouse-down and the mouse-up, as exactly the Option flag, for either button")
    func optionRidesOnTheClicksEvents() throws {
        for button: CGMouseButton in [.left, .right] {
            let option = try events(button, .option)
            #expect(option.map(\.flags) == [.maskAlternate, .maskAlternate])
            // Only the flags differ from the plain click.
            let plain = try events(button, [])
            #expect(zip(option, plain).allSatisfy { Array(fields($0).dropFirst(2)) == Array(fields($1).dropFirst(2)) && $0.type == $1.type })
        }
    }

    @Test("A click with modifiers tries the real click alone: no press, no learned method, nothing for a folded item")
    func aModifiedClickIsARealClickOrNothing() {
        let learned: [ConcealedItemOpenMethod?] = [nil] + ConcealedItemOpenMethod.allCases
        for button: CGMouseButton in [.left, .right] {
            for method in learned {
                for showInMenuBar in [false, true] {
                    for onAnotherDisplay in [false, true] {
                        #expect(ConcealedItemOpenMethod.openAttempts(
                            for: button, learned: method, showInMenuBar: showInMenuBar, onAnotherDisplay: onAnotherDisplay, modifiers: .option
                        ) == [[.revealAndClick]])
                        #expect(ConcealedItemOpenMethod.openAttempts(
                            for: button, learned: method, showInMenuBar: showInMenuBar, onAnotherDisplay: onAnotherDisplay, folded: true, modifiers: .option
                        ).isEmpty)
                    }
                }
            }
            #expect(!ClickAttemptPolicy.pressesFirst(true, button: button, modifiers: .option))
        }
        // Without modifiers, as before.
        #expect(ClickAttemptPolicy.pressesFirst(true, button: .left, modifiers: []))
        #expect(!ClickAttemptPolicy.pressesFirst(true, button: .right, modifiers: []))
        #expect(!ClickAttemptPolicy.pressesFirst(false, button: .left, modifiers: []))
        #expect(ConcealedItemOpenMethod.openAttempts(for: .left, learned: nil) == [[.pressInPlace], [.revealAndPress, .revealAndClick]])
    }

    @Test("A delivered click with modifiers is not a refusal, seen or not; a plain one still needs a reaction")
    func aDeliveredModifiedClickIsNotARefusal() {
        #expect(ClickAttemptPolicy.revealedClickOpened(didReact: true, modifiers: []))
        #expect(!ClickAttemptPolicy.revealedClickOpened(didReact: false, modifiers: []))
        #expect(ClickAttemptPolicy.revealedClickOpened(didReact: false, modifiers: .option))
    }

    @Test("No press stands in for a click with modifiers; every press may for a plain click")
    func onlyAPlainClickMayBePressed() {
        #expect(ClickAttemptPolicy.mayPress(modifiers: []))
        #expect(!ClickAttemptPolicy.mayPress(modifiers: .option))
    }

    @Test("Every member maps to its own flag, and a set carries exactly its members' flags")
    func everyMemberHasItsFlag() {
        for (member, flag) in ItemClickModifiers.flagForMember {
            #expect(member.eventFlags == flag)
            #expect(!flag.isEmpty)
        }
        let all = ItemClickModifiers(ItemClickModifiers.flagForMember.map(\.member))
        #expect(all.eventFlags == CGEventFlags(ItemClickModifiers.flagForMember.map(\.flag)))
        // Every member the type declares is in the table (option is the only one today).
        #expect(Set(ItemClickModifiers.flagForMember.map(\.member.rawValue)) == [ItemClickModifiers.option.rawValue])
    }

    @Test("Search's ⌥Return Option-clicks and ⌥⌘Return Option-right-clicks; only those carry modifiers, and a refusal is said")
    func searchsOptionVariants() {
        #expect(SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: .option)) == .optionClick)
        #expect(SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: [.option, .command])) == .optionRightClick)
        #expect(SearchActivation.allCases.filter { !$0.clickModifiers.isEmpty } == [.optionClick, .optionRightClick])
        #expect(SearchActivation.allCases.allSatisfy { $0.clickModifiers.isEmpty == ($0.failureNotice(itemName: "X") == nil) })
        #expect(SearchActivation.optionClick.announcement(itemName: "Wi-Fi") == "Option-clicked Wi-Fi")
        #expect(SearchActivation.optionRightClick.footerTitle(itemIsInTheBar: true) == "Option-Right-Click")
        // The key equivalent each variant shows is the combination that chooses it.
        for activation in SearchActivation.allCases {
            #expect(SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: activation.returnKeyModifiers)) == activation)
        }
    }
}
