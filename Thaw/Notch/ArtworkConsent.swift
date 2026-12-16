//
//  ArtworkConsent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import NotchCore

/// Consent belongs to the host. Profiles, sync, imports and module preferences cannot grant it.
nonisolated enum ArtworkConsent {
    static let lookupKey = "NotchArtworkLookup"
    static let playersKey = "NotchArtworkLookupApps"
    static let module: ModuleID = "nowPlaying"

    static let players: [(id: String, name: String)] = [
        ("com.tidal.desktop", "TIDAL"),
        ("com.deezer.deezer-desktop", "Deezer"),
        ("com.amazon.music", "Amazon Music"),
        ("com.apple.Safari", "Safari"),
        ("com.apple.SafariTechnologyPreview", "Safari Technology Preview"),
        ("com.google.Chrome", "Google Chrome"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("com.brave.Browser", "Brave"),
        ("company.thebrowser.Browser", "Arc"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
    ]

    /// These play local files, non-album content, or already supply catalogue covers.
    static let excluded: Set<String> = [
        "com.apple.Music", "com.apple.podcasts", "com.apple.iBooksX", "com.apple.QuickTimePlayerX",
        "org.videolan.vlc", "com.colliderli.iina", "com.swinsian.Swinsian", "co.brushedtype.doppler-macos",
        "com.spotify.client",
    ]

    static func eligible(_ player: String) -> Bool {
        guard player.utf8.count <= 255, player.contains("."), !player.hasPrefix("."), !player.hasSuffix("."),
              !player.contains(".."), player.utf8.allSatisfy({ byte in
                  (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte) || byte == 45 || byte == 46
              })
        else { return false }
        return !excluded.contains { $0.caseInsensitiveCompare(player) == .orderedSame }
    }

    /// Unknown, corrupt and non-Boolean values cannot opt a user in.
    static func isOn(_ value: Any?) -> Bool {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }

    static func enabled(in store: UserDefaults) -> Bool {
        isOn(store.object(forKey: lookupKey))
    }

    static func selected(in store: UserDefaults) -> Set<String> {
        let selections = store.dictionary(forKey: playersKey) ?? [:]
        return Set(selections.compactMap { isOn($0.value) && eligible($0.key) ? $0.key : nil })
    }

    static func set(_ enabled: Bool, for player: String, in store: UserDefaults) {
        guard eligible(player) else { return }
        var chosen = selected(in: store)
        if enabled { chosen.insert(player) } else { chosen.remove(player) }
        store.set(Dictionary(uniqueKeysWithValues: chosen.map { ($0, true) }), forKey: playersKey)
    }

    static func allows(_ player: String, in store: UserDefaults) -> Bool {
        enabled(in: store) && NotchNetworkAccess.isAllowed(module, store: store) && eligible(player)
            && isOn(store.dictionary(forKey: playersKey)?[player])
    }

    static func reset(in store: UserDefaults) {
        store.removeObject(forKey: lookupKey)
        store.removeObject(forKey: playersKey)
    }

    /// Only the foreground, unlocked login session may start or continue a lookup.
    static func unlocked(session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) -> Bool {
        guard let session, isOn(session[kCGSessionOnConsoleKey as String]) else { return false }
        guard let locked = session[ScreenLock.sessionKey] else { return true }
        guard let value = locked as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return !value.boolValue
    }

    @MainActor
    static func observe(in store: UserDefaults, action: @escaping @MainActor @Sendable () -> Void) -> [NSKeyValueObservation] {
        [
            store.observe(\.notchNetworkModules) { _, _ in Task { @MainActor in action() } },
            store.observe(\.notchArtworkLookup) { _, _ in Task { @MainActor in action() } },
            store.observe(\.notchArtworkLookupApps) { _, _ in Task { @MainActor in action() } },
        ]
    }
}

extension UserDefaults {
    @objc(NotchArtworkLookup) dynamic var notchArtworkLookup: Bool {
        ArtworkConsent.enabled(in: self)
    }

    @objc(NotchArtworkLookupApps) dynamic var notchArtworkLookupApps: [String: Bool]? {
        dictionary(forKey: ArtworkConsent.playersKey) as? [String: Bool]
    }
}
