//
//  FocusProfileSession.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The profile a Focus switched away from, so its end can switch back (PRF-007, PRF-015). Shaped like a trigger's
/// TriggerProfileSession, without its stored override: whether you switched during the Focus is read from the profile
/// in place at each decision (isOverridden).
nonisolated struct FocusProfileSession: Codable, Equatable {
    /// The Focus profile applied last: the latest one when one Focus follows another.
    var applied: UUID
    /// The profile in place when the first Focus began, or yours when another Focus followed your switch. Nil when the
    /// Focus profile was already in place: there is nothing to go back to.
    var restoreTo: UUID?
    /// The Space or display choice when the Focus began; nil when the Space key wasn't published yet, so unknown.
    var choiceAtStart: AutomaticProfileChoice?
    /// The attempt that set this Focus's settings. Older sessions use the profile comparison instead.
    var settingsOwner: UUID?

    /// What a Focus end does.
    enum End: Equatable {
        /// Leave the profile in place.
        case keep
        /// Today's revert: the Space's profile, else the display's (ProfileManager.applyProfileForSpaceOrDisplay).
        case revertToBinding
        /// Switch back to the profile from before the Focus.
        case restore(UUID)
    }

    /// Something other than the Focus switched while it was on: you, Shortcuts, a link, a trigger, or Create Profile.
    /// Nil in place (a deletion, or an undone create) isn't a choice.
    static func isOverridden(_ session: Self, inPlace: UUID?, settingsOwner: UUID? = nil) -> Bool {
        if let owner = session.settingsOwner { return owner != settingsOwner && inPlace != session.applied }
        return inPlace != nil && inPlace != session.applied
    }

    /// The Focus end's decision; the first rule that holds wins.
    /// 1. Profiles off: nothing switches.
    /// 2. You switched during the Focus: yours stays, over a Space or display change too.
    /// 3. The Space or display choice changed during the Focus (unknown counts as unchanged): today's revert.
    /// 4. The profile from before is still listed: it comes back, or stays when it's already in place (another Focus
    ///    picked it), with no second write of its layout.
    /// 5. Otherwise, with no session too: today's revert.
    static func decide(
        _ session: Self?,
        profilesOn: Bool,
        inPlace: UUID?,
        choiceNow: AutomaticProfileChoice?,
        settingsOwner: UUID? = nil,
        listed: (UUID) -> Bool
    ) -> End {
        guard profilesOn else { return .keep }
        guard let session else { return .revertToBinding }
        if isOverridden(session, inPlace: inPlace, settingsOwner: settingsOwner) { return .keep }
        // A mixed Focus apply supplied settings even when there is no fully active profile.
        let effectiveProfile = session.settingsOwner == nil ? inPlace : session.applied
        if let start = session.choiceAtStart, let choiceNow, start != choiceNow { return .revertToBinding }
        if let back = session.restoreTo, listed(back) { return back == effectiveProfile ? .keep : .restore(back) }
        return .revertToBinding
    }

    /// What a Focus start does with the session, given the profile in place before anything is written.
    enum Start: Equatable {
        /// Begin a session.
        case begin(FocusProfileSession)
        /// The same Focus again, and you switched meanwhile: don't apply its profile over yours.
        case keepYours
        /// Carry on: the session as it now is.
        case carryOn(FocusProfileSession)
    }

    static func start(
        _ session: Self?,
        requested: UUID,
        inPlace: UUID?,
        choiceNow: AutomaticProfileChoice?,
        settingsOwner: UUID? = nil
    ) -> Start {
        guard var session else {
            return .begin(Self(applied: requested, restoreTo: inPlace == requested ? nil : inPlace, choiceAtStart: choiceNow))
        }
        let overridden = isOverridden(session, inPlace: inPlace, settingsOwner: settingsOwner)
        if session.applied == requested {
            return overridden ? .keepYours : .carryOn(session)
        }
        if overridden {
            session.restoreTo = inPlace
        }
        session.applied = requested
        session.settingsOwner = nil
        return .carryOn(session)
    }
}

/// The app's one Focus session, kept for the next launch. Only the app process loads or writes it: the Settings
/// process builds no record and never runs performSetup, where the session is loaded.
@MainActor
final class FocusSessionStore {
    /// The session saved under one defaults key, as JSON.
    nonisolated struct Record {
        static let key = Defaults.Key.focusProfileSession.rawValue

        let defaults: UserDefaults

        init(defaults: UserDefaults = Defaults.store) {
            self.defaults = defaults
        }

        var session: FocusProfileSession? {
            get { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(FocusProfileSession.self, from: $0) } }
            nonmutating set {
                if let newValue, let data = try? JSONEncoder().encode(newValue) {
                    defaults.set(data, forKey: Self.key)
                } else {
                    defaults.removeObject(forKey: Self.key)
                }
            }
        }
    }

    /// Nil in the Settings process and for a manager pointed at a test directory.
    let record: Record?
    private(set) var session: FocusProfileSession?

    init(record: Record?) {
        self.record = record
    }

    /// Takes up the session left from before this launch.
    func load() {
        session = record?.session
    }

    func set(_ session: FocusProfileSession) {
        self.session = session
        record?.session = session
    }

    /// Returns the session and clears it, at once, so a Focus start that runs after can't have its new one wiped.
    func take() -> FocusProfileSession? {
        defer { clear() }
        return session
    }

    func clear() {
        session = nil
        record?.session = nil
    }
}
