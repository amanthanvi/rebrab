//
//  RebrabScriptActionsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

@MainActor
@Suite("AppleScript actions and replies")
struct RebrabScriptActionsTests {
    @MainActor
    private final class Fixture {
        let fake = FakeLauncherEnvironment()
        let grants = SettingsURIDeputyGrants()
        var calls = [RebrabScriptCommand]()
        var isReady = true
        var published = true
        var revokeOnPress = false
        var admission: DeputyAdmission { DeputyAdmission(grants: grants, epoch: grants.epoch) }

        var actions: RebrabScriptActions {
            RebrabScriptActions(
                launcher: fake.environment,
                engineReady: { self.isReady },
                hasReadItems: { self.published },
                section: { self.calls.append(.section($0)) },
                search: { self.calls.append(.search($0)) },
                settings: { self.calls.append(.settings) },
                show: { id, _ in self.calls.append(.showItem(id)) },
                press: { id, click, deputy in
                    #expect(deputy.isStillValid())
                    self.calls.append(.press(id, click))
                    if self.revokeOnPress { self.grants.clear(because: "test") }
                    return self.fake.activationOutcome
                }
            )
        }

        func send(_ command: RebrabScriptCommand) async throws -> RebrabScriptReply {
            let access = RebrabScriptAccess(
                grants: grants,
                session: .init(read: { (false, true) }),
                enabled: { true },
                zen: { false }
            )
            return try await actions.run(command, access: access, admission: command.operation == nil ? nil : admission)
        }
    }

    @Test("JSON and the native list contain only the launcher's ordered items")
    func inventory() async throws {
        let fixture = Fixture()
        fixture.fake.items = [
            .init(id: "z:a", name: "Line\n\"2\"", section: "hidden", bundleId: nil),
            .init(id: "a:🕰", name: "Clock", section: "visible", bundleId: "a"),
        ]
        let answer = try await fixture.send(.listItems(includingIcons: false))
        guard case let .text(json) = answer else {
            Issue.record("Expected a JSON reply")
            return
        }
        let list = try JSONDecoder().decode(LauncherURIPayload.ItemList.self, from: Data(json.utf8))
        #expect(list.items == fixture.fake.items)
        #expect(list.version == LauncherURIPayload.version)
        let identifiers = try await fixture.send(.identifiers)
        #expect(identifiers == .identifiers(["z:a", "a:🕰"]))
        let reply = NSAppleEventDescriptor.record()
        identifiers.write(to: reply)
        let value = try #require(reply.paramDescriptor(forKeyword: keyDirectObject))
        #expect(value.numberOfItems == 2)
        #expect(value.atIndex(2)?.stringValue == "a:🕰")
    }

    @Test("Icons come only from screened rows, once per known app, and never when omitted")
    func icons() async throws {
        let fixture = Fixture()
        fixture.fake.items = [
            .init(id: "a:one", name: "One", section: "visible", bundleId: "a"),
            .init(id: "a:two", name: "Two", section: "hidden", bundleId: "a"),
            .init(id: "b:three", name: "Three", section: "hidden", bundleId: nil),
            .init(id: "c:four", name: "Four", section: "hidden", bundleId: "c"),
        ]
        var reads = [String]()
        var actions = fixture.actions
        actions.icon = { bundle in
            reads.append(bundle)
            return bundle == "a" ? Data([1, 2, 3]) : nil
        }
        let access = RebrabScriptAccess(session: .init(read: { (false, true) }), enabled: { true }, zen: { false })
        _ = try await actions.run(.listItems(includingIcons: false), access: access, admission: fixture.admission)
        #expect(reads.isEmpty)
        let answer = try await actions.run(.listItems(includingIcons: true), access: access, admission: fixture.admission)
        guard case let .text(json) = answer else {
            Issue.record("Expected icons")
            return
        }
        let dictionary = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(dictionary["applicationIcons"] as? [String: String] == ["a": "AQID"])
        #expect(reads == ["a", "c"])
    }

    @Test("A missing grant or unread bar is never an empty inventory")
    func unavailable() async throws {
        let fixture = Fixture()
        fixture.isReady = false
        await #expect(throws: RebrabScriptError.notReady) { try await fixture.send(.listItems(includingIcons: false)) }
        fixture.isReady = true
        fixture.fake.hasPermission = false
        await #expect(throws: RebrabScriptError.missingAccessibility) { try await fixture.send(.identifiers) }
        fixture.fake.hasPermission = true
        fixture.published = false
        await #expect(throws: RebrabScriptError.notReady) { try await fixture.send(.listItems(includingIcons: false)) }
        #expect(fixture.fake.itemReads == 0)
    }

    @Test("Profile metadata and the result belong to the exact requested UUID")
    func profiles() async throws {
        let fixture = Fixture()
        let id = fixture.fake.addProfile(named: "Work", active: true)
        let answer = try await fixture.send(.listProfiles)
        guard case let .text(json) = answer else {
            Issue.record("Expected profile metadata")
            return
        }
        let list = try JSONDecoder().decode(LauncherURIPayload.ProfileList.self, from: Data(json.utf8))
        #expect(list.activeProfileId == id.uuidString)
        #expect(list.profiles.map(\.name) == ["Work"])
        await #expect(throws: RebrabScriptError.unavailable) { try await fixture.send(.applyProfile(UUID())) }
        fixture.fake.layoutVerdict = .refused(.missingGrant)
        let applied = try await fixture.send(.applyProfile(id))
        guard case let .text(result) = applied else {
            Issue.record("Expected a layout outcome")
            return
        }
        let reply = try JSONDecoder().decode(LauncherURIPayload.ProfileApplication.self, from: Data(result.utf8))
        #expect(reply.outcome == "layoutRefused")
        #expect(reply.settingsApplied == true)
        #expect(fixture.fake.appliedProfileIDs == [id])
        fixture.fake.profilesOn = false
        await #expect(throws: RebrabScriptError.unavailable) { try await fixture.send(.applyProfile(id)) }
        #expect(fixture.fake.appliedProfileIDs == [id])
    }

    @Test("The dispatch preserves each action and never retries a modified press as a plain click")
    func dispatch() async throws {
        let fixture = Fixture()
        let commands: [RebrabScriptCommand] = [
            .settings, .section(.show), .section(.hide), .section(.toggle), .section(.toggleAlways),
            .search(""), .search("one & two"), .showItem("example:id"),
        ]
        for command in commands {
            #expect(try await fixture.send(command) == .nothing)
        }
        #expect(fixture.calls == commands)
        for click in RebrabScriptCommand.Click.allCases {
            let command = RebrabScriptCommand.press("org.example:item", click)
            #expect(try await fixture.send(command) == .clicked(true))
            #expect(fixture.calls.last == command)
        }
        fixture.fake.activationOutcome = .completed(reactionObserved: false)
        #expect(try await fixture.send(.press("example:id", .right)) == .clicked(false))
        fixture.fake.activationOutcome = .identityUnverified
        await #expect(throws: RebrabScriptError.failed) { try await fixture.send(.press("example:id", .optionRight)) }
        #expect(fixture.calls.last == .press("example:id", .optionRight))
        fixture.revokeOnPress = true
        fixture.fake.activationOutcome = .completed(reactionObserved: true)
        await #expect(throws: RebrabScriptError.denied) { try await fixture.send(.press("example:id", .left)) }
    }

    @Test("Failures return an Apple Event error without a direct result")
    func errorReply() {
        let reply = NSAppleEventDescriptor.record()
        RebrabScriptReply.failure(.denied).write(to: reply)
        #expect(reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value == Int32(errAEEventNotPermitted))
        #expect(reply.paramDescriptor(forKeyword: keyErrorString)?.stringValue?.isEmpty == false)
        #expect(reply.paramDescriptor(forKeyword: keyDirectObject) == nil)
    }
}
