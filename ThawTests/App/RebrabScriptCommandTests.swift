//
//  RebrabScriptCommandTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

@MainActor
@Suite("AppleScript dictionary and event arguments")
struct RebrabScriptCommandTests {
    typealias Command = RebrabScriptCommand
    typealias Event = Command.Event

    private func event(_ action: Event, text: String? = nil) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: Command.suite,
            eventID: action.code,
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        if let text { event.setParam(NSAppleEventDescriptor(string: text), forKeyword: keyDirectObject) }
        return event
    }

    @Test("The built app exports exactly the handled event codes and click types")
    func dictionary() throws {
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSAppleScriptEnabled") as? Bool == true)
        #expect(Bundle.main.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String == "Rebrab.sdef")
        let url = try #require(Bundle.main.url(forResource: "Rebrab", withExtension: "sdef"))
        let file = try XMLDocument(contentsOf: url, options: .nodeLoadExternalEntitiesNever)
        let codes = try file.nodes(forXPath: "//command/@code").compactMap(\.stringValue)
        #expect(codes.sorted() == Event.allCases.map { "Rbrb" + $0.rawValue }.sorted())
        let clicks = try file.nodes(forXPath: "//enumerator/@code").compactMap(\.stringValue)
        #expect(clicks.sorted() == Command.Click.allCases.map(\.rawValue).sorted())
    }

    @Test("Application icons are opt-in and only valid on an item list")
    func iconOption() throws {
        let request = event(.listItems)
        request.setParam(NSAppleEventDescriptor(boolean: true), forKeyword: Command.iconKey)
        #expect(try Command.parse(request) == .listItems(includingIcons: true))
        request.setParam(NSAppleEventDescriptor(boolean: false), forKeyword: Command.iconKey)
        #expect(try Command.parse(request) == .listItems(includingIcons: false))
        request.setParam(NSAppleEventDescriptor(string: "true"), forKeyword: Command.iconKey)
        #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(request) }
        let bad = event(.show)
        bad.setParam(NSAppleEventDescriptor(boolean: true), forKeyword: Command.iconKey)
        #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(bad) }
    }

    @Test("An empty search and a literal prefill are distinct")
    func queries() throws {
        #expect(try Command.parse(event(.search)) == .search(""))
        let query = "💬 \"&layout=extended\"\n>test"
        #expect(try Command.parse(event(.search, text: query)) == .search(query))
        #expect(throws: RebrabScriptError.invalidArgument) {
            try Command.parse(event(.search, text: String(repeating: "a", count: 16_385)))
        }
    }

    @Test("Clicks use the listed identifier and exactly the requested variant")
    func clicks() throws {
        let id = "org.example:⌚️"
        let press = event(.press, text: id)
        #expect(try Command.parse(press) == .press(id, .left))
        for click in Command.Click.allCases {
            press.setParam(NSAppleEventDescriptor(enumCode: click.code), forKeyword: Command.clickKey)
            #expect(try Command.parse(press) == .press(id, click))
        }
        press.setParam(NSAppleEventDescriptor(enumCode: 1), forKeyword: Command.clickKey)
        #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(press) }
        press.setParam(NSAppleEventDescriptor(string: "left"), forKeyword: Command.clickKey)
        #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(press) }
    }

    @Test("An absent, mistyped or ambiguous argument never invokes another action")
    func badInput() throws {
        for action in [Event.press, .showItem, .applyProfile] {
            #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(event(action)) }
            #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(event(action, text: "")) }
            let number = event(action)
            number.setParam(NSAppleEventDescriptor(int32: 42), forKeyword: keyDirectObject)
            #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(number) }
        }
        #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(event(.applyProfile, text: "work")) }
        #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(event(.hide, text: "x")) }
        let wrongCommand = event(.showItem, text: "org.example:item")
        wrongCommand.setParam(NSAppleEventDescriptor(enumCode: Command.Click.left.code), forKeyword: Command.clickKey)
        #expect(throws: RebrabScriptError.invalidArgument) { try Command.parse(wrongCommand) }
    }

    @Test("Explicit section states are idempotent and Zen permits closing only")
    func sectionChanges() throws {
        typealias Action = Command.SectionAction
        #expect(try !Action.hide.needsToggle(isHidden: true, zen: false))
        #expect(try !Action.show.needsToggle(isHidden: false, zen: false))
        #expect(try !Action.hide.needsToggle(isHidden: true, zen: true))
        #expect(try Action.hide.needsToggle(isHidden: false, zen: true))
        #expect(try Action.toggle.needsToggle(isHidden: false, zen: true))
        for action in [Action.show, .toggle, .toggleAlways] {
            #expect(try action.needsToggle(isHidden: true, zen: false))
            #expect(throws: RebrabScriptError.zenActive) { try action.needsToggle(isHidden: true, zen: true) }
        }
    }

    @Test("Section and profile commands carry only their declared arguments")
    func simpleCommands() throws {
        let id = UUID()
        #expect(try Command.parse(event(.applyProfile, text: id.uuidString)) == .applyProfile(id))
        #expect(try Command.parse(event(.showItem, text: "app:item")) == .showItem("app:item"))
        #expect(try Command.parse(event(.listItems)) == .listItems(includingIcons: false))
        #expect(try Command.parse(event(.identifiers)) == .identifiers)
        #expect(try Command.parse(event(.listProfiles)) == .listProfiles)
        #expect(try Command.parse(event(.toggle)) == .section(.toggle))
        #expect(try Command.parse(event(.toggleAlways)) == .section(.toggleAlways))
        #expect(try Command.parse(event(.show)) == .section(.show))
        #expect(try Command.parse(event(.hide)) == .section(.hide))
        #expect(try Command.parse(event(.settings)) == .settings)
    }
}
