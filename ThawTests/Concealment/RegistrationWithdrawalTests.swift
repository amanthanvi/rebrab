//
//  RegistrationWithdrawalTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
import ThawModuleKit
@testable import Thaw

/// B02, B04, B07 and B08 (#416): Remove, Off and Reset withdraw the ordinary item holds, section hold and Spaces watches
/// before their first write, read live, keep built-ins, reconcile once on every exit and confirm only what is gone.
@MainActor
@Suite("Privacy withdraws ordinary registrations (B02, B04, B07, B08)", .serialized, .scratchDefaults)
struct RegistrationWithdrawalTests {
    typealias Link = ApprovalsSettingsLink
    private let ordinary = "com.example.holder"
    private let other = "com.example.other"
    private let builtIn = "com.amanthanvi.rebrab.module.widgets"

    // MARK: B04

    @Test("The app reads the live registries when an action runs, not when its handler was made, on both entry points")
    func privacyResolvesLiveRegistries() throws {
        let stores = PrivacyStores()
        // The handler and the in-app context exist before any registry does, as at the app's launch.
        let context = stores.context()
        var live = context
        live.registrations = PrivacyRegistrations()
        let run = try #require(Link.app(context: live).immediateRequests[Link.edit])
        #expect(HeldItemReveals.current == nil, "no item holds yet")

        let items = HeldItemReveals(reveal: { _ in }, conceal: { _ in })
        items.makeCurrent()
        let previousSection = HeldSectionReveals.current
        let section = HeldSectionReveals(isRevealed: { false }, reveal: {}, conceal: {})
        section.makeCurrent()
        defer {
            HeldSectionReveals.current = previousSection
            SpaceReporter.shared.unwatch(sender: ordinary)
        }

        for viaPipe in [true, false] {
            try PrivacyStores.seed([ordinary, other])
            items.hold("\(ordinary):Item", for: ordinary)
            section.hold(for: ordinary)
            SpaceReporter.shared.watch(sender: ordinary)
            let remove = Link.Edit.remove(bundleID: ordinary)
            let outcome: Link.Outcome?
            if viaPipe {
                let payload = try #require(SettingsLinkPayload.encode(remove))
                outcome = try SettingsLinkPayload.decode(Link.Outcome.self, from: run(payload))
            } else {
                outcome = try Link.editInApp(remove, context: live)
            }
            #expect(outcome == .committed(Link.StoredApprovals.read().snapshot(isEnabled: true)))
            #expect(!items.senders.contains(ordinary) && !section.senders.contains(ordinary))
            #expect(!SpaceReporter.shared.watchers.contains(ordinary), "\(viaPipe ? "detached" : "in-app")")
        }
    }

    @Test("A Remove with nothing registered makes no item holds, so no quit watcher starts")
    func emptyRemoveCreatesNothing() throws {
        try #require(HeldItemReveals.current == nil, "the test host made no item holds")
        let stores = PrivacyStores()
        var context = stores.context()
        context.registrations = PrivacyRegistrations()
        try PrivacyStores.seed([ordinary])
        _ = try Link.editInApp(.remove(bundleID: ordinary), context: context)
        #expect(HeldItemReveals.current == nil)
    }

    @Test("Off and Reset withdraw every ordinary registration before their first write, keep built-ins, and On restores none")
    func massReleaseKeepsBuiltIns() throws {
        for reset in [false, true] {
            let stores = PrivacyStores()
            let reg = ScratchRegistrations()
            reg.builtIns = [builtIn]
            try PrivacyStores.seed([ordinary, other])
            reg.registerAll(ordinary, item: "\(ordinary):A")
            reg.registerAll(other, item: "\(other):B")
            reg.registerAll(builtIn, item: "\(builtIn):W")
            var atFirstWrite: [Bool]?
            let context = stores.context(registrations: reg.registrations, write: { value, key in
                if atFirstWrite == nil { atFirstWrite = [ordinary, other, builtIn].map(reg.holdsAnything) }
                Defaults.set(value, forKey: key)
            })
            if reset {
                try AppSettings().resetAllowedApps(approvals: context, remove: { key in
                    if atFirstWrite == nil { atFirstWrite = [ordinary, other, builtIn].map(reg.holdsAnything) }
                    Defaults.removeObject(forKey: key)
                })
            } else {
                #expect(try stores.commit(.setSwitch(on: false), context: context) != .unconfirmed)
            }
            #expect(atFirstWrite == [false, false, true], reset ? "Reset" : "Off")
            #expect(!reg.holdsAnything(ordinary) && !reg.holdsAnything(other))
            #expect(reg.items.isHeld("\(builtIn):W") && reg.section.senders == [builtIn] && reg.spaces.watchers == [builtIn])
            #expect(reg.itemsHidden.sorted() == ["\(ordinary):A", "\(other):B"])
            #expect(reg.sectionConceals == 0, "the built-in still holds the section")

            // On restores nothing.
            #expect(try stores.commit(.setSwitch(on: true), context: context) != .unconfirmed)
            #expect(!reg.holdsAnything(ordinary) && !reg.holdsAnything(other))
        }
    }

    @Test("End, Add and On withdraw nothing")
    func endAddAndOnLeaveRegistrations() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([ordinary])
        reg.registerAll(ordinary, item: "\(ordinary):A")
        let context = stores.context(registrations: reg.registrations)
        _ = try stores.commit(.endAccess, context: context)
        _ = try stores.commit(.setSwitch(on: true), context: context)
        _ = try stores.commit(.add(bundleID: other, signingID: other, pin: .team("TEAMA00001")), context: context)
        #expect(reg.holdsAnything(ordinary) && reg.itemsHidden.isEmpty && reg.sectionConceals == 0)
    }

    @Test("A new owner registered while the withdrawal is reconciled fails the final check, and its presentation survives")
    func newOwnerDuringReconciliationIsUncertain() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([ordinary])
        reg.registerAll(ordinary, item: "\(ordinary):A")
        // The item's conceal runs inside the reconciliation; the app holds it again from there, as a reentrant route would.
        var reentered = false
        reg.items = HeldItemReveals(
            reveal: { reg.itemsShown.append($0) },
            conceal: { identifier in
                reg.itemsHidden.append(identifier)
                guard !reentered else { return }
                reentered = true
                reg.items.hold(identifier, for: ordinary)
            }
        )
        reg.items.hold("\(ordinary):A", for: ordinary)
        let outcome = try stores.commit(.remove(bundleID: ordinary), context: stores.context(registrations: reg.registrations))
        #expect(outcome == .unconfirmed)
        #expect(reg.items.isHeld("\(ordinary):A"), "the newer owner survives")
        #expect(reg.itemsShown.last == "\(ordinary):A", "and its presentation is shown")
    }

    @Test("A new owner registered while Reset's withdrawal is reconciled fails Reset's final check, and its presentation survives")
    func newOwnerDuringResetReconciliationIsUncertain() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([ordinary])
        // As for Remove: the item's conceal runs inside Reset's reconciliation, and the app holds it again from there.
        var reentered = false
        reg.items = HeldItemReveals(
            reveal: { reg.itemsShown.append($0) },
            conceal: { identifier in
                reg.itemsHidden.append(identifier)
                guard !reentered else { return }
                reentered = true
                reg.items.hold(identifier, for: ordinary)
            }
        )
        reg.items.hold("\(ordinary):A", for: ordinary)
        #expect(throws: AppSettings.ResetUnconfirmed()) {
            try AppSettings().resetAllowedApps(approvals: stores.context(registrations: reg.registrations))
        }
        #expect(reentered)
        #expect(reg.items.isHeld("\(ordinary):A"), "the newer owner survives")
        #expect(reg.itemsShown.last == "\(ordinary):A", "and its presentation is shown")
    }

    // MARK: B07

    @Test("A write that throws after the withdrawal still reconciles once, restores nothing and reports uncertainty")
    func throwAfterWithdrawalReconcilesOnce() throws {
        struct Boom: Error {}
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([ordinary])
        reg.registerAll(ordinary, item: "\(ordinary):A")
        let context = stores.context(registrations: reg.registrations, write: { _, _ in throw Boom() })
        #expect(throws: Link.UncertainEdit.self) { try stores.commit(.setSwitch(on: false), context: context) }
        #expect(reg.itemsHidden == ["\(ordinary):A"] && reg.sectionConceals == 1, "once")
        #expect(!reg.holdsAnything(ordinary), "nothing restored")
    }

    @Test("A confirmed action reconciles once, before its readback")
    func successReconcilesOnceBeforeReadback() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([ordinary])
        reg.registerAll(ordinary, item: "\(ordinary):A")
        var concealedBeforeRead = false
        var context = stores.context(registrations: reg.registrations)
        let read = context.read
        var reads = 0
        context.read = {
            reads += 1
            if reads == 2 { concealedBeforeRead = reg.itemsHidden == ["\(ordinary):A"] }
            return read()
        }
        #expect(try stores.commit(.setSwitch(on: false), context: context) != .unconfirmed)
        #expect(concealedBeforeRead, "the readback came after the concealment")
        #expect(reg.itemsHidden.count == 1 && reg.sectionConceals == 1)
    }

    @Test("A preference the reconciliation changes is caught by the readback that follows it")
    func reconciliationChangeIsReadBack() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([ordinary])
        reg.section = HeldSectionReveals(
            isRevealed: { reg.sectionRevealed },
            reveal: { reg.sectionRevealed = true },
            conceal: {
                reg.sectionRevealed = false
                Defaults.set(true, forKey: .settingsURIEnabled)
            }
        )
        reg.section.hold(for: ordinary)
        let outcome = try stores.commit(.setSwitch(on: false), context: stores.context(registrations: reg.registrations))
        #expect(outcome == .unconfirmed)
        #expect(!reg.holdsAnything(ordinary), "the holdings stay withdrawn")
    }

    @Test("An item held again by someone else before the concealment keeps its presentation")
    func physicalStepRechecksOwners() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        reg.builtIns = [builtIn]
        try PrivacyStores.seed([ordinary])
        reg.items.hold("\(ordinary):A", for: ordinary)
        let context = stores.context(registrations: reg.registrations, write: { value, key in
            if !reg.items.isHeld("\(ordinary):A") { reg.items.hold("\(ordinary):A", for: builtIn) }
            Defaults.set(value, forKey: key)
        })
        _ = try stores.commit(.setSwitch(on: false), context: context)
        #expect(reg.itemsHidden.isEmpty, "the built-in's hold came first")
        #expect(reg.items.isHeld("\(ordinary):A"))
    }

    // MARK: B02

    @Test("A stray row naming a built-in releases none of its holdings; an ordinary row's really go")
    func strayBuiltInRowKeepsTrustedHoldings() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        reg.builtIns = [builtIn]
        try PrivacyStores.seed([builtIn, ordinary])
        reg.registerAll(builtIn, item: "\(builtIn):W")
        reg.registerAll(ordinary, item: "\(ordinary):A")
        let context = stores.context(registrations: reg.registrations)
        #expect(try stores.commit(.remove(bundleID: builtIn), context: context) != .unconfirmed)
        #expect(reg.holdsAnything(builtIn) && reg.itemsHidden.isEmpty)
        #expect(try stores.commit(.remove(bundleID: ordinary), context: context) != .unconfirmed)
        #expect(!reg.holdsAnything(ordinary) && reg.itemsHidden == ["\(ordinary):A"])
        #expect(reg.holdsAnything(builtIn))
    }

    @Test("A holder's own release stays keyed by its own spelling after Privacy matched it by another")
    func senderKeyedReleaseSurvivesSpelling() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        let composed = "com.example.caf\u{E9}"
        let decomposed = "com.example.cafe\u{301}"
        try PrivacyStores.seed([decomposed, other])
        reg.registerAll(composed, item: "\(other):A")
        reg.registerAll(other, item: "\(other):A")
        _ = try stores.commit(.remove(bundleID: decomposed), context: stores.context(registrations: reg.registrations))
        #expect(!reg.holdsAnything(composed), "Privacy matched the family by Swift ==")
        reg.items.release("\(other):A", for: other)
        reg.section.release(for: other)
        reg.spaces.unwatch(sender: other)
        #expect(!reg.holdsAnything(other))
        #expect(reg.itemsHidden == ["\(other):A"] && reg.sectionConceals == 1)
    }

    // MARK: B08

    @Test("A Space change queued before the withdrawal sends nothing after it, a survivor still gets reports, and a new watch works")
    func spacesWithdrawalUsesTheDebouncedReporter() async throws {
        for action in ["Remove", "Off", "Reset"] {
            let stores = PrivacyStores()
            let reg = ScratchRegistrations()
            try PrivacyStores.seed([ordinary])
            let clock = ContinuousClock.now
            // Each switch goes to a new Space, so the coalescer passes every one of them on.
            let space = SpaceCounter()
            let changes = SpaceChanges(activeSpaceID: { space.next() }, shownSpaceIDs: { [] }, now: { clock })
            let (feed, input) = AsyncStream<SpaceSignal>.makeStream()
            changes.start(feed: feed)
            reg.spaces.start(changes: changes)
            defer {
                reg.spaces.stop()
                changes.stop()
            }
            reg.spaces.watch(sender: ordinary)
            #expect(reg.posted == 1)
            input.yield(.activeSpace)
            let context = stores.context(registrations: reg.registrations)
            switch action {
            case "Remove": _ = try stores.commit(.remove(bundleID: ordinary), context: context)
            case "Off": _ = try stores.commit(.setSwitch(on: false), context: context)
            default: try AppSettings().resetAllowedApps(approvals: context)
            }
            try await Task.sleep(for: .milliseconds(400))
            #expect(reg.posted == 1, "\(action): the queued change found nobody watching")
            input.yield(.activeSpace)
            try await Task.sleep(for: .milliseconds(400))
            #expect(reg.posted == 1, "\(action): nor did a later one")
            #expect(reg.spaces.isListening, "\(action): the reporter keeps listening")

            reg.spaces.watch(sender: builtIn)
            #expect(reg.posted == 2, "\(action): a new watch is answered without a new reporter")
            input.yield(.activeSpace)
            #expect(await wait { reg.posted == 3 }, "\(action): and gets the shared report")
        }
    }

    @Test("A watcher outside the withdrawal keeps getting the shared report")
    func survivingWatcherKeepsReports() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        reg.builtIns = [builtIn]
        try PrivacyStores.seed([ordinary])
        reg.spaces.watch(sender: ordinary)
        reg.spaces.watch(sender: builtIn)
        _ = try stores.commit(.setSwitch(on: false), context: stores.context(registrations: reg.registrations))
        #expect(reg.spaces.watchers == [builtIn])
        reg.spaces.spacesChanged()
        #expect(reg.posted == 3)
    }

    @Test("End leaves the Spaces watch and its delivery alone")
    func endLeavesSpacesWatch() async throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([ordinary])
        reg.spaces.watch(sender: ordinary)
        _ = try stores.commit(.endAccess, context: stores.context(registrations: reg.registrations))
        reg.spaces.spacesChanged()
        #expect(reg.posted == 2)
    }

    /// A new Space ID each time the active Space is read.
    private final class SpaceCounter: @unchecked Sendable {
        private var value: CGSSpaceID = 1
        func next() -> CGSSpaceID {
            value += 1
            return value
        }
    }

    private func wait(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0 ..< 300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
