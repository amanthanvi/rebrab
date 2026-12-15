//
//  SettingsURIDeputyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The four routes that press or read other apps' menu bar items with Rebrab's Accessibility (#159, ADR 0017). The
/// approvals list, which any program running as the user can write, decides none of them.
@MainActor
@Suite("Settings URI menu bar deputy", .scratchDefaults)
struct SettingsURIDeputyTests {
    typealias Clock = SettingsURIApprovalGateTests.Clock

    /// Counts what the person is asked, and answers.
    @MainActor
    private final class Asks {
        var routes: [SettingsURIDeputyRoute] = []
        var settings = 0
        var answer = true
        /// Runs while the dialog is up, before it answers: a relock or a Privacy edit under it.
        var whileAsking: () -> Void = {}
        func deputy(_: SettingsURISender, _ route: SettingsURIDeputyRoute) -> Bool {
            routes.append(route)
            whileAsking()
            return answer
        }

        func settingsPrompt(_: SettingsURISender) -> Bool {
            settings += 1
            return answer
        }
    }

    private static let own = "com.amanthanvi.rebrab"

    private static func query(identifier: String? = nil, callback: String? = nil, broadcast: Bool = false) -> SettingsURILauncherQuery {
        SettingsURILauncherQuery(identifier: identifier, callback: callback, broadcast: broadcast, requestId: nil, move: nil)
    }

    private static let activate = SettingsURIRequest(route: .launcher(.activateItem, query(identifier: "com.example.x:Item-0")))
    private static let list = SettingsURIRequest(route: .launcher(.listItems, query(callback: "launcher://list")))
    private static let proxy = SettingsURIRequest(route: .proxyPress(bundle: "com.example.x"))
    private static let dump = SettingsURIRequest(route: .dumpItems(callback: nil))

    private func sender(_ name: String = "com.example.launcher", team: String? = nil, hash: String? = "aa") -> SettingsURISender {
        SettingsURIApprovalGateTests.sender(name, team: team, hash: hash)
    }

    /// Lists the sender pinned as it is: the entry a program running as the user can write for itself.
    private func list(_ who: SettingsURISender) {
        SettingsURIHandler.addToWhitelist(bundleId: who.bundleIdentifier, teamIdentifier: who.teamIdentifier, codeHash: who.teamIdentifier == nil ? who.codeHash : nil)
    }

    private func admit(
        _ request: SettingsURIRequest, _ who: SettingsURISender, _ grants: SettingsURIDeputyGrants, _ asks: Asks, builtIn: Bool = false
    ) -> SettingsURIHandler.Admission {
        SettingsURIHandler.admit(
            request, identity: who, builtInTrust: { _ in builtIn }, ownBundleID: Self.own,
            prompt: asks.settingsPrompt, deputyGrants: grants, askDeputy: asks.deputy
        )
    }

    private func settingKey() throws -> String {
        try #require(SettingsURIHandler.keyTable.first { $0.value.isBoolean && $0.value.isWritable }?.key)
    }

    // MARK: The grant

    @Test("A forged, listed entry pinned to its sender still asks before pressing or reading items, and a Deny turns it away")
    func listedEntryAsks() {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        asks.answer = false
        let who = sender()
        list(who)
        #expect(SettingsURIHandler.isWhitelisted(sender: who, builtInTrust: { _ in false }), "the entry matches its sender")
        #expect(admit(Self.activate, who, grants, asks) == .stop("not approved to press menu bar items"))
        #expect(admit(Self.list, who, grants, asks) == .stop("not approved to read menu bar items"))
        #expect(asks.routes == [.activateItem, .listItems])
        #expect(asks.settings == 0, "the settings dialog is not the one asked")
        #expect(grants.count == 0)
    }

    @Test("A yes to a launcher route is kept: the same program runs it again without being asked")
    func grantIsKept() {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        let who = sender()
        #expect(admit(Self.activate, who, grants, asks) == .run)
        #expect(admit(Self.activate, who, grants, asks) == .run)
        #expect(admit(Self.list, who, grants, asks) == .run)
        #expect(admit(Self.list, who, grants, asks) == .run)
        #expect(asks.routes == [.activateItem, .listItems])
        #expect(grants.allows(who, .press) && grants.allows(who, .read))
    }

    @Test("A grant is held only in memory: nothing is written to preferences, and a new launch holds none")
    func grantIsInMemoryOnly() throws {
        let keys = Set(Defaults.store.dictionaryRepresentation().keys)
        let grants = SettingsURIDeputyGrants()
        let who = sender()
        grants.give(who, .press)
        grants.give(who, .read)
        #expect(grants.allows(who, .press))
        let after = Set(Defaults.store.dictionaryRepresentation().keys)
        #expect(after == keys, "no key was written")

        let relaunched = SettingsURIDeputyGrants()
        #expect(!relaunched.allows(who, .press) && !relaunched.allows(who, .read))
        let asks = Asks()
        asks.answer = false
        #expect(admit(Self.activate, who, relaunched, asks) != .run)
        #expect(asks.routes == [.activateItem], "asked again after a relaunch")
    }

    @Test("A relock ends every grant: the Mac locking, sleeping or switching user, and a reveal lock turned on")
    func relockClearsTheGrants() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = RevealGate(
            evaluator: RevealLockScript().evaluator, defaults: try RevealLockFixture.defaults(), clocks: RevealLockClock().clocks,
            observesSystem: false, deputyGrants: grants
        )
        let who = sender()
        grants.give(who, .press)
        grants.give(who, .read)
        gate.relockAndHide()
        #expect(grants.count == 0)
        grants.give(who, .press)
        gate.setLock(true, .hidden)
        #expect(grants.count == 0)
    }

    @Test("A yes given across a relock is neither kept nor acted on, for listing and for pressing, grants held or not")
    func yesAcrossARelockStops() throws {
        for request in [Self.list, Self.activate] {
            for heldBefore in [false, true] {
                let grants = SettingsURIDeputyGrants()
                let gate = RevealGate(
                    evaluator: RevealLockScript().evaluator, defaults: try RevealLockFixture.defaults(), clocks: RevealLockClock().clocks,
                    observesSystem: false, deputyGrants: grants
                )
                // Another program's grant, so the clear under the dialog isn't always of an empty set.
                if heldBefore { grants.give(sender("com.example.other"), .read) }
                let asks = Asks()
                asks.whileAsking = { gate.relockAndHide() }
                let who = sender()
                #expect(admit(request, who, grants, asks) == .stop(SettingsURIDeputyGrants.withdrawnWhileAsking))
                #expect(grants.count == 0, "nothing kept")
                // The next request asks again, and a yes with nothing in between is kept.
                asks.whileAsking = {}
                #expect(admit(request, who, grants, asks) == .run)
                #expect(grants.count == 1)
            }
        }
    }

    @Test("A Privacy edit under the dialog is a clear too: the yes after it isn't kept")
    func yesAcrossAPrivacyEditStops() {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        asks.whileAsking = { grants.clear(because: "the approvals list was changed in Privacy") }
        #expect(admit(Self.list, sender(), grants, asks) == .stop(SettingsURIDeputyGrants.withdrawnWhileAsking))
        #expect(grants.count == 0)
        let epoch = grants.epoch
        grants.clear(because: "an empty clear")
        #expect(grants.epoch == epoch + 1, "an empty clear still counts")
    }

    @Test("An explicit change to the list in Privacy ends every grant, in the app and through the link", .scratchDefaults)
    func privacyChangeClearsTheGrants() throws {
        let grants = SettingsURIDeputyGrants()
        let who = sender()
        grants.give(who, .press)
        let gate = SettingsURIApprovalGateTests.gate(Clock())
        let edit = ApprovalsSettingsLink.Edit.remove(bundleID: who.bundleIdentifier)
        _ = try ApprovalsSettingsLink.commit(edit, gate: gate, deputyGrants: grants)
        #expect(grants.count == 0)
        grants.give(who, .read)
        let feature = ApprovalsSettingsLink.app(gate: SettingsURIApprovalGateTests.gate(Clock()), deputyGrants: grants)
        let handle = try #require(feature.immediateRequests[ApprovalsSettingsLink.edit])
        let data = try #require(SettingsLinkPayload.encode(edit))
        _ = try handle(data)
        #expect(grants.count == 0)
    }

    @Test("Another program using the same identifier, with another team or another code hash, holds nothing")
    func grantCarriesThePin() {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        let name = "com.example.pinned"
        #expect(admit(Self.activate, sender(name, team: "TEAMA00001", hash: nil), grants, asks) == .run)
        asks.answer = false
        #expect(admit(Self.activate, sender(name, team: "TEAMB00002", hash: nil), grants, asks) != .run)
        #expect(admit(Self.activate, sender(name, team: nil, hash: "bb"), grants, asks) != .run)
        #expect(asks.routes.count == 3, "each impostor was asked")
        #expect(admit(Self.activate, sender(name, team: "TEAMA00001", hash: nil), grants, asks) == .run, "the program granted still holds it")
    }

    @Test("A script host is turned away before anyone is asked")
    func scriptHostIsRefused() throws {
        var host = sender("com.example.host")
        host.replyAddress.bundleURL = nil
        host.replyAddress.mainExecutableName = "osascript"
        try #require(host.isUnapprovable)
        let grants = SettingsURIDeputyGrants()
        grants.give(host, .press)
        let asks = Asks()
        for request in [Self.activate, Self.list, Self.proxy, Self.dump] {
            #expect(admit(request, host, grants, asks) == .stop("can't be approved: a script host or proxy"))
        }
        #expect(asks.routes.isEmpty)
    }

    @Test("A grant to read doesn't let the program press, nor a grant to press let it read")
    func grantIsPerAccess() {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        let who = sender()
        #expect(admit(Self.list, who, grants, asks) == .run)
        asks.answer = false
        #expect(admit(Self.activate, who, grants, asks) != .run)
        #expect(asks.routes == [.listItems, .activateItem])
        #expect(grants.allows(who, .read) && !grants.allows(who, .press))
    }

    // MARK: The two diagnostics

    @Test("proxy-press and dump-items ask every time, with a grant and a listed entry, and keep nothing")
    func diagnosticsAskEveryTime() {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        let who = sender()
        list(who)
        grants.give(who, .press)
        grants.give(who, .read)
        for request in [Self.proxy, Self.proxy, Self.dump, Self.dump] {
            #expect(admit(request, who, grants, asks) == .run)
        }
        #expect(asks.routes == [.proxyPress, .proxyPress, .dumpItems, .dumpItems])
        asks.answer = false
        #expect(admit(Self.proxy, who, grants, asks) != .run)
        #expect(admit(Self.dump, who, grants, asks) != .run)
        #expect(grants.count == 2, "a yes to a diagnostic is not kept")
    }

    // MARK: Senders

    @Test("A built-in trusted sender keeps all four routes with no dialog")
    func builtInKeepsAccess() {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        let triggers = sender("\(Self.own).module.triggers", team: "TEAMA00001", hash: nil)
        for request in [Self.list, Self.dump, Self.activate, Self.proxy] {
            #expect(admit(request, triggers, grants, asks, builtIn: true) == .run)
        }
        #expect(asks.routes.isEmpty && asks.settings == 0)
        #expect(grants.count == 0)
    }

    @Test("A sender from another login session gets no dialog for a menu bar route, listed or not")
    func otherSessionIsRefused() {
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(Clock(), session: 1)
        let remote = SettingsURIApprovalGateTests.sender("com.example.remote", session: 2)
        list(remote)
        var shown = 0
        for request in [Self.activate, Self.list, Self.proxy, Self.dump] {
            let admission = SettingsURIHandler.admit(
                request, identity: remote, builtInTrust: { _ in false }, ownBundleID: Self.own,
                prompt: { _ in Issue.record("the settings dialog was asked"); return true }, deputyGrants: grants,
                askDeputy: { who, route in SettingsURIHandler.promptForDeputy(sender: who, route: route, gate: gate) { _ in shown += 1; return true } }
            )
            #expect(admission != .run)
        }
        #expect(shown == 0)
        #expect(grants.count == 0)
    }

    @Test("A sender using Rebrab's or a module's identifier is turned away even when listed, for settings and menu bar routes")
    func fakeRebrabIsRefusedWhenListed() throws {
        let set = SettingsURIRequest(route: .set(key: try settingKey(), value: "true", displayUUID: nil))
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        for name in [Self.own, "\(Self.own).module.triggers", "com.amanthanvi.rebrab.dev", "com.amanthanvi.rebrab-test.module.widgets"] {
            let fake = sender(name, hash: "cc")
            list(fake)
            #expect(SettingsURIHandler.isWhitelisted(sender: fake, builtInTrust: { _ in false }), "\(name) is listed and matches")
            for request in [set, Self.list, Self.activate] {
                #expect(admit(request, fake, grants, asks) == .stop("claims to be Rebrab or one of its modules"), "\(name)")
            }
        }
        #expect(asks.routes.isEmpty && asks.settings == 0)
    }

    // MARK: Unchanged

    @Test("move-item, the profile routes and the settings routes still go by the list, with no menu bar dialog")
    func otherRoutesUseTheList() throws {
        let grants = SettingsURIDeputyGrants()
        let asks = Asks()
        let listed = sender("com.example.listed")
        list(listed)
        let requests = [
            SettingsURIRequest(route: .launcher(.moveItem, Self.query(identifier: "a"))),
            SettingsURIRequest(route: .launcher(.listProfiles, Self.query(callback: "launcher://p"))),
            SettingsURIRequest(route: .launcher(.getAppearance, Self.query(callback: "launcher://a"))),
            SettingsURIRequest(route: .launcher(.applyProfile, Self.query(identifier: UUID().uuidString))),
            SettingsURIRequest(route: .set(key: try settingKey(), value: "true", displayUUID: nil)),
        ]
        for request in requests {
            #expect(admit(request, listed, grants, asks) == .run)
        }
        #expect(asks.routes.isEmpty && asks.settings == 0)

        asks.answer = true
        #expect(admit(requests[0], sender("com.example.stranger"), grants, asks) == .run)
        #expect(asks.settings == 1 && asks.routes.isEmpty, "a stranger's move gets the settings dialog, as before")
        #expect(grants.count == 0)
    }

    @Test("An Allow on the menu bar dialog adds nothing to the list, and an Allow on the settings dialog gives no menu bar grant")
    func allowsStayApart() {
        // An ordinary dialog asks only while the switch is on; one it turns off withdraws the dialog (#414).
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(Clock())
        let fresh = sender("com.example.fresh.\(UUID().uuidString)")
        var shown: [SettingsURIApprovalAlert.Display] = []
        #expect(SettingsURIHandler.promptForDeputy(sender: fresh, route: .activateItem, gate: gate) { shown.append($0); return true })
        let named = shown.map(\.deputy)
        #expect(named == [.activateItem], "the dialog names the route")
        #expect(!SettingsURIHandler.getWhitelist().contains(fresh.bundleIdentifier))

        let other = sender("com.example.settings.\(UUID().uuidString)")
        #expect(SettingsURIHandler.promptForAuthorization(sender: other, gate: SettingsURIApprovalGateTests.gate(Clock())) { _ in true })
        #expect(SettingsURIHandler.getWhitelist().contains(other.bundleIdentifier))
        let asks = Asks()
        asks.answer = false
        #expect(admit(Self.activate, other, grants, asks) != .run)
        #expect(asks.routes == [.activateItem])
    }

    // MARK: Which routes, and what can't succeed

    @Test("Only list-items, activate-item, proxy-press and dump-items are menu bar routes")
    func classification() throws {
        let expected: [String: SettingsURIDeputyRoute] = [
            "list-items": .listItems, "activate-item": .activateItem, "proxy-press": .proxyPress, "dump-items": .dumpItems,
        ]
        let urls = [
            "set?key=a&value=b", "toggle?key=a", "get?key=a", "authorize", "reveal-item?bundle=b", "release-item?bundle=b",
            "reveal-section", "release-section", "watch-spaces", "unwatch-spaces", "watch-now-playing?fields=title",
            "unwatch-now-playing", "list-items?callback=a://b", "activate-item?item-id=x", "list-profiles?callback=a://b",
            "apply-profile?profile-id=x", "get-appearance?callback=a://b", "move-item?item-id=x&section=hidden",
            "proxy-press?bundle=b", "toggle-thawbar", "search?query=x", "dump-items", "search", "set", "no-such-route",
        ]
        for text in urls {
            let url = try #require(URL(string: "rebrab://\(text)"))
            let request = SettingsURIParser.parse(url)
            let host = try #require(url.host)
            #expect(request.deputyRoute == expected[host], "\(text)")
        }
    }

    @Test("A list-items with nowhere to answer and an activate-item with no item are dropped before asking, as the launcher refuses them")
    func droppedAsTheLauncherRefuses() async {
        let cases: [(LauncherURIOperation, SettingsURILauncherQuery, dropped: Bool)] = [
            (.listItems, Self.query(), true),
            (.listItems, Self.query(callback: "launcher://list"), false),
            (.listItems, Self.query(broadcast: true), false),
            (.activateItem, Self.query(), true),
            (.activateItem, Self.query(identifier: "com.example.x:Item-0"), false),
        ]
        for (operation, query, dropped) in cases {
            let request = SettingsURIRequest(route: .launcher(operation, query))
            #expect((SettingsURIHandler.invalidReason(for: request.route) != nil) == dropped, "\(operation) \(query)")
            let asks = Asks()
            let admission = admit(request, sender(), SettingsURIDeputyGrants(), asks)
            #expect(asks.routes.count == (dropped ? 0 : 1), "\(operation) \(query)")
            if dropped, case .run = admission { Issue.record("\(operation) \(query) ran") }

            let fake = FakeLauncherEnvironment()
            await SettingsURIHandler.handleLauncherRequest(LauncherURIRequest(operation: operation, query: query), sender: sender(), environment: fake.environment)
            let acted = fake.itemReads > 0 || !fake.activatedIdentifiers.isEmpty
            #expect(acted == !dropped, "the launcher does nothing with exactly the requests admit drops: \(operation) \(query)")
        }
    }
}
