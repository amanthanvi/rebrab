//
//  FocusProfileSessionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// PRF-007: what a Focus start and end decide, as values.
@Suite("Focus profile session")
struct FocusProfileSessionTests {
    private typealias Session = FocusProfileSession
    private static let focus = UUID(), before = UUID(), yours = UUID(), other = UUID()
    private static let session = Session(applied: focus, restoreTo: before, choiceAtStart: .space(key: "A"))

    private func decide(
        _ session: Session? = Self.session,
        profilesOn: Bool = true,
        inPlace: UUID? = Self.focus,
        choiceNow: AutomaticProfileChoice? = .space(key: "A"),
        listed: Bool = true
    ) -> Session.End {
        Session.decide(session, profilesOn: profilesOn, inPlace: inPlace, choiceNow: choiceNow, listed: { _ in listed })
    }

    @Test("The end, rule by rule, first match wins")
    func endRules() {
        #expect(decide(profilesOn: false, inPlace: Self.yours, choiceNow: .space(key: "B")) == .keep, "1 over everything")
        #expect(decide(nil) == .revertToBinding, "no session: today's revert")
        #expect(decide(inPlace: Self.yours, choiceNow: .space(key: "B")) == .keep, "2 over 3")
        #expect(decide(choiceNow: .space(key: "B")) == .revertToBinding, "3")
        #expect(decide(choiceNow: .display(uuid: "D")) == .revertToBinding, "3, to another kind")
        #expect(decide(choiceNow: nil) == .restore(Self.before), "unknown now counts as unchanged")
        #expect(decide(Session(applied: Self.focus, restoreTo: Self.before, choiceAtStart: nil), choiceNow: .space(key: "B")) == .restore(Self.before),
                "unknown at the start counts as unchanged")
        #expect(decide() == .restore(Self.before), "4")
        #expect(decide(inPlace: nil) == .restore(Self.before), "nil in place isn't yours")
        #expect(decide(Session(applied: Self.before, restoreTo: Self.before, choiceAtStart: .space(key: "A")), inPlace: Self.before) == .keep,
                "4: already in place, so nothing is applied again")
        #expect(decide(listed: false) == .revertToBinding, "5: not listed")
        #expect(decide(Session(applied: Self.focus, restoreTo: nil, choiceAtStart: .space(key: "A"))) == .revertToBinding, "5: nothing to restore")
    }

    @Test("The override is read from the profile in place, never stored")
    func override() {
        #expect(Session.isOverridden(Self.session, inPlace: Self.yours))
        #expect(!Session.isOverridden(Self.session, inPlace: Self.focus))
        #expect(!Session.isOverridden(Self.session, inPlace: nil))
    }

    @Test("The start: begin, carry on, keep yours, and a second Focus")
    func startRules() {
        #expect(Session.start(nil, requested: Self.focus, inPlace: Self.before, choiceNow: AutomaticProfileChoice.none)
            == .begin(Session(applied: Self.focus, restoreTo: Self.before, choiceAtStart: AutomaticProfileChoice.none)))
        #expect(Session.start(nil, requested: Self.focus, inPlace: Self.focus, choiceNow: nil)
            == .begin(Session(applied: Self.focus, restoreTo: nil, choiceAtStart: nil)), "the Focus's own profile in place: nothing to restore")
        #expect(Session.start(Self.session, requested: Self.focus, inPlace: Self.focus, choiceNow: AutomaticProfileChoice.none) == .carryOn(Self.session))
        #expect(Session.start(Self.session, requested: Self.focus, inPlace: Self.yours, choiceNow: AutomaticProfileChoice.none) == .keepYours)
        #expect(Session.start(Self.session, requested: Self.other, inPlace: Self.focus, choiceNow: AutomaticProfileChoice.none)
            == .carryOn(Session(applied: Self.other, restoreTo: Self.before, choiceAtStart: .space(key: "A"))))
        #expect(Session.start(Self.session, requested: Self.other, inPlace: Self.yours, choiceNow: AutomaticProfileChoice.none)
            == .carryOn(Session(applied: Self.other, restoreTo: Self.yours, choiceAtStart: .space(key: "A"))), "after your switch, yours")
    }

    @Test("A session round-trips through its stored form")
    func roundTrip() throws {
        for choice: AutomaticProfileChoice? in [.space(key: "A"), .display(uuid: "D"), AutomaticProfileChoice.none, nil] {
            let session = Session(applied: Self.focus, restoreTo: Self.before, choiceAtStart: choice)
            let decoded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
            #expect(decoded == session)
        }
    }

    @Test("Focus still restores the previous profile after a mixed apply and a relaunch")
    func mixedFocusRestoresOnlyWhenItStillOwnsSettings() throws {
        let owner = UUID()
        let original = Session(applied: Self.focus, restoreTo: Self.before, choiceAtStart: .space(key: "A"), settingsOwner: owner)
        let session = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(original))
        #expect(Session.decide(session, profilesOn: true, inPlace: nil, choiceNow: .space(key: "A"), settingsOwner: owner, listed: { _ in true })
            == .restore(Self.before))
        #expect(Session.decide(session, profilesOn: true, inPlace: Self.before, choiceNow: .space(key: "A"), settingsOwner: owner, listed: { _ in true })
            == .restore(Self.before), "last fully applied history does not stand in for the settings owner")
        #expect(Session.decide(session, profilesOn: true, inPlace: nil, choiceNow: .space(key: "A"), settingsOwner: UUID(), listed: { _ in true })
            == .keep, "a newer mixed apply owns the settings")
        #expect(Session.decide(session, profilesOn: true, inPlace: Self.other, choiceNow: .space(key: "A"), settingsOwner: UUID(), listed: { _ in true })
            == .keep, "a newer fully applied profile stays in place")
        #expect(Session.decide(session, profilesOn: true, inPlace: nil, choiceNow: .space(key: "B"), settingsOwner: owner, listed: { _ in true })
            == .revertToBinding)
    }
}
