//
//  TriggerStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Saves the triggers in the module's own defaults, and brings the "when an app runs" rules of earlier
/// builds along. Data it can't read stays where it is until the user resets it.
public struct TriggerStore {
    /// The key the triggers are stored under.
    public static let storageKey = "TriggersV2"
    /// The key the app-running rules were stored under, in the module's defaults and in
    /// Thaw's, where they lived before triggers became a module.
    public static let legacyStorageKey = "AppRunningTriggersV1"
    /// Set once Thaw's own triggers were looked at, so a reset, which removes the keys, isn't undone.
    static let importedFromThawKey = "AppRunningTriggersImportedFromThaw"

    private struct Saved: Codable {
        var version = 2
        var triggers: [Trigger]
    }

    private struct LegacySaved: Codable {
        var version = 1
        var rules: [AppRunningTrigger]
    }

    public enum Loaded: Equatable {
        case triggers([Trigger])
        /// Present but not readable. Nothing was changed.
        case unreadable
    }

    private let store: UserDefaults

    public init(store: UserDefaults = .standard) {
        self.store = store
    }

    public func load() -> Loaded {
        if store.object(forKey: Self.storageKey) != nil {
            return decodeCurrent()
        }
        guard store.object(forKey: Self.legacyStorageKey) != nil else { return .triggers([]) }
        guard let triggers = decodeLegacy() else { return .unreadable }
        // Written at once, so the move happens one time and the old key can stay as it was.
        try? save(triggers)
        return .triggers(triggers)
    }

    public func save(_ triggers: [Trigger]) throws {
        store.set(try JSONEncoder().encode(Saved(triggers: triggers)), forKey: Self.storageKey)
    }

    /// Removes the triggers, and the old rules with them, so they aren't brought back.
    public func reset() {
        store.removeObject(forKey: Self.storageKey)
        store.removeObject(forKey: Self.legacyStorageKey)
        store.removeObject(forKey: Self.sessionKey)
    }

    /// The key the profile switch to undo is kept under, so a restart can still undo it.
    static let sessionKey = "TriggerProfileSessionV1"

    public func loadSession() -> TriggerProfileSession? {
        store.data(forKey: Self.sessionKey).flatMap { try? JSONDecoder().decode(TriggerProfileSession.self, from: $0) }
    }

    public func saveSession(_ session: TriggerProfileSession?) {
        if let session, let data = try? JSONEncoder().encode(session) {
            store.set(data, forKey: Self.sessionKey)
        } else {
            store.removeObject(forKey: Self.sessionKey)
        }
    }

    private func decodeCurrent() -> Loaded {
        guard let data = store.data(forKey: Self.storageKey),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.version == 2,
              saved.triggers.allSatisfy(\.isValid),
              Set(saved.triggers.map(\.id)).count == saved.triggers.count
        else { return .unreadable }
        return .triggers(saved.triggers)
    }

    private func decodeLegacy() -> [Trigger]? {
        guard let data = store.data(forKey: Self.legacyStorageKey),
              let saved = try? JSONDecoder().decode(LegacySaved.self, from: data),
              saved.version == 1,
              saved.rules.allSatisfy(\.isValid),
              Set(saved.rules.map(\.id)).count == saved.rules.count
        else { return nil }
        return saved.rules.map(\.trigger)
    }

    /// Copies the rules Thaw saved before triggers became a module, once: only when this store
    /// has none of its own, and never again after that. A launch that can't read Thaw's settings
    /// doesn't count, so a later one still imports them.
    public static func importFromThaw(into store: UserDefaults, hostDefaults: UserDefaults?) {
        guard !store.bool(forKey: importedFromThawKey), let hostDefaults else { return }
        store.set(true, forKey: importedFromThawKey)
        guard store.object(forKey: storageKey) == nil,
              store.object(forKey: legacyStorageKey) == nil,
              let data = hostDefaults.data(forKey: legacyStorageKey)
        else { return }
        store.set(data, forKey: legacyStorageKey)
    }
}
