//
//  Defaults.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Typed access to the app's UserDefaults domain.
///
/// Forwards to store with a typed Key, so each settings name is spelled once.
/// Missing values, coercion and thread safety are UserDefaults' own.
nonisolated enum Defaults {
    /// The store every accessor below reads and writes.
    ///
    /// Tests and Xcode previews assign this, pointing at a scratch suite, since
    /// per-key restore cannot protect the real domain under parallel tests. The
    /// unchecked annotation covers that setup reassignment.
    static nonisolated(unsafe) var store: UserDefaults = .standard {
        didSet {
            // A scratch suite starts with no registered defaults, so re-register
            // whenever the facade is pointed somewhere new.
            registerDefaults()
        }
    }

    /// Returns a dictionary containing the keys and values for
    /// the defaults meant to be seen by all applications.
    static var globalDomain: [String: Any] {
        _ = registered
        return store.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
    }

    static func object(forKey key: Key) -> Any? {
        _ = registered
        return store.object(forKey: key.rawValue)
    }

    static func string(forKey key: Key) -> String? {
        _ = registered
        return store.string(forKey: key.rawValue)
    }

    static func array(forKey key: Key) -> [Any]? {
        _ = registered
        return store.array(forKey: key.rawValue)
    }

    static func dictionary(forKey key: Key) -> [String: Any]? {
        _ = registered
        return store.dictionary(forKey: key.rawValue)
    }

    static func data(forKey key: Key) -> Data? {
        _ = registered
        return store.data(forKey: key.rawValue)
    }

    static func stringArray(forKey key: Key) -> [String]? {
        _ = registered
        return store.stringArray(forKey: key.rawValue)
    }

    static func integer(forKey key: Key) -> Int {
        _ = registered
        return store.integer(forKey: key.rawValue)
    }

    static func double(forKey key: Key) -> Double {
        _ = registered
        return store.double(forKey: key.rawValue)
    }

    static func bool(forKey key: Key) -> Bool {
        _ = registered
        return store.bool(forKey: key.rawValue)
    }

    static func url(forKey key: Key) -> URL? {
        _ = registered
        return store.url(forKey: key.rawValue)
    }

    static func set(_ value: Any?, forKey key: Key) {
        _ = registered
        store.set(value, forKey: key.rawValue)
    }

    static func removeObject(forKey key: Key) {
        _ = registered
        store.removeObject(forKey: key.rawValue)
    }

    /// Retrieves the value for the given key, and, if it is
    /// present, assigns it to the given inout parameter.
    static func ifPresent<Value>(key: Key, assign value: inout Value) {
        if let found = object(forKey: key) as? Value {
            value = found
        }
    }

    /// Retrieves the value for the given key, and, if it is present, performs the given closure.
    static func ifPresent<Value>(key: Key, body: (Value) throws -> Void) rethrows {
        if let found = object(forKey: key) as? Value {
            try body(found)
        }
    }

    /// The documented defaults that are plist values, keyed for registration.
    ///
    /// Values UserDefaults cannot hold are omitted; their readers fall back to
    /// DefaultValue. Computed because Any is not Sendable. A key is registered by exactly one of the
    /// registrationFragments, so the order they merge in never decides a value.
    private static var defaultRegistrationValues: [Key: Any] {
        registrationFragments.reduce(into: [:]) { merged, fragment in
            merged.merge(fragment.values) { first, _ in first }
        }
    }

    /// The registered defaults, one fragment per area, each declared beside that area's DefaultValue in
    /// its Defaults+<Area>.swift file. A new area adds its fragment here; a new setting in an existing
    /// area adds a line to that area's fragment.
    static var registrationFragments: [(area: String, values: [Key: Any])] {
        [
            ("general", generalRegistrations),
            ("thawBar", thawBarRegistrations),
            ("reveal", revealRegistrations),
            ("sections", sectionsRegistrations),
            ("layout", layoutRegistrations),
            ("takeovers", takeoverRegistrations),
            ("diagnostics", diagnosticsRegistrations),
            ("search", searchRegistrations),
            ("display", displayRegistrations),
            ("eventDelivery", eventDeliveryRegistrations),
        ]
    }

    /// Registers defaultRegistrationValues against store.
    ///
    /// register(defaults:) layers the values below anything already written,
    /// so a user's stored choice always wins and this never overwrites one.
    static func registerDefaults() {
        let values = Dictionary(
            uniqueKeysWithValues: defaultRegistrationValues.map { ($0.key.rawValue, $0.value) }
        )
        store.register(defaults: values)
    }

    /// Runs registerDefaults() on first use.
    ///
    /// Every accessor reads this first, so registration never depends on
    /// app-launch code.
    private static let registered: Void = registerDefaults()
}

extension Defaults {
    /// Each setting's default value, declared in the Defaults+<Area>.swift file for its area.
    nonisolated enum DefaultValue {}
}
