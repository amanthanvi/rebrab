//
//  ClipboardStoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation
import LocalAuthentication
@testable import NotchClipboard
import Security
import Testing

@Suite("Protected clipboard history")
struct ClipboardStoreTests {
    @Test func consentIsStrict() throws {
        var settings = ClipboardSettings()
        #expect(!settings.enabled)
        settings.privacy = true
        settings.recording = true
        #expect(!settings.enabled)
        settings.disclosure = ClipboardSettings.currentDisclosure - 1
        #expect(!settings.enabled)
        settings.disclosure = ClipboardSettings.currentDisclosure
        #expect(settings.enabled)
        let data = try JSONEncoder().encode(settings)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["deleteAfterDrag"] = NSNull()
        #expect(throws: (any Error).self) {
            try ClipboardSettings.decode(JSONSerialization.data(withJSONObject: object))
        }
        object.removeValue(forKey: "deleteAfterDrag")
        #expect(try !ClipboardSettings.decode(JSONSerialization.data(withJSONObject: object)).deleteAfterDrag)
        object["unexpected"] = true
        #expect(throws: (any Error).self) {
            try ClipboardSettings.decode(JSONSerialization.data(withJSONObject: object))
        }
    }

    @Test func encryptedRetentionAndExactActions() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let configuration = ClipboardSettings()
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let text = "PRIVATE-CANARY-891"
        let context = "org.example.privateCanary"
        let permit = fixture.gate.issue()
        try store.record(.text(text), app: context, now: now, settings: configuration, permit: permit)
        let initial = try #require(store.rows(now: now, settings: configuration, permit: permit).first)
        #expect(initial.matches("app:privateCanary kind:text CANARY"))
        #expect(!initial.matches("kind:image"))
        try store.record(.text(text), app: context, now: now, settings: configuration, permit: permit)
        let rows = try store.rows(now: now, settings: configuration, permit: permit)
        #expect(rows.count == 1)
        let current = try #require(rows.first)
        #expect(throws: ClipboardFailure.stale) {
            try store.item(initial.revision, now: now, permit: permit)
        }
        #expect(try store.item(current.revision, now: now, permit: permit) == .text(text))
        let held = try ClipDatabase(url: fixture.path.appending(path: "history.sqlite"), key: fixture.keys.key(.history, create: false))
        defer { withExtendedLifetime(held) {} }
        try store.record(.text("WAL-CANARY-121"), app: context, now: now, settings: configuration, permit: permit)
        let files = try FileManager.default.contentsOfDirectory(at: fixture.path, includingPropertiesForKeys: nil)
        #expect(files.contains { $0.lastPathComponent.hasSuffix("-wal") })
        #expect(files.contains { $0.lastPathComponent.hasSuffix("-shm") })
        for url in files {
            let data = try Data(contentsOf: url)
            for canary in [text, context, "WAL-CANARY-121", "1900000000", "captured", "digest"] {
                #expect(data.range(of: Data(canary.utf8)) == nil)
            }
        }
        fixture.gate.invalidate()
        #expect(throws: ClipboardFailure.revoked) {
            try store.record(.text("forbidden"), app: nil, now: now, settings: configuration, permit: permit)
        }
        let later = now.addingTimeInterval(86400)
        #expect(try store.rows(now: later, settings: configuration, permit: fixture.gate.issue()).isEmpty)
    }
}

extension ClipboardStoreTests {
    @Test func interruptedClearRetiresTheHistoryKeyAndResumesSettingsOnly() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let permit = fixture.gate.issue()
        let store = fixture.store
        var settings = ClipboardSettings.authorized
        settings.ignoredApps = ["org.example.privateCanary"]
        settings.deleteAfterDrag = true
        try store.save(settings, permit: permit)
        try store.record(.text("fixture"), app: nil, now: .now, settings: settings, permit: permit)
        let protectedSettings = try Data(contentsOf: fixture.path.appending(path: "settings.bin"))
        #expect(protectedSettings.range(of: Data("org.example.privateCanary".utf8)) == nil)
        fixture.keys.refuses.withLock { $0 = true }
        #expect(throws: ClipboardFailure.failedClear) { try store.clear(permit: permit) }
        #expect(throws: ClipboardFailure.failedClear) {
            try store.rows(now: .now, settings: settings, permit: permit)
        }
        fixture.keys.refuses.withLock { $0 = false }
        #expect(try fixture.store.loadSettings(permit: permit) == settings)
        #expect(try store.rows(now: .now, settings: settings, permit: permit).isEmpty)
        #expect(throws: ClipboardFailure.unavailable) { try fixture.keys.key(.history, create: false) }
        var corrupted = protectedSettings
        corrupted[0] ^= 1
        try corrupted.write(to: fixture.path.appending(path: "settings.bin"))
        #expect(throws: ClipboardFailure.invalid) { try store.loadSettings(permit: permit) }
    }

    @Test func changingRetentionPrunesOldItemsButPinsSurvive() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let permit = fixture.gate.issue()
        let store = fixture.store
        var settings = ClipboardSettings.authorized
        settings.itemLimit = 1
        let now = Date()
        try store.record(.text("keep"), app: nil, now: now, settings: settings, permit: permit)
        let row = try #require(store.rows(now: now, settings: settings, permit: permit).first)
        try store.edit(row.id, .pin, now: now, settings: settings, permit: permit)
        try store.record(.text("first"), app: nil, now: now.addingTimeInterval(1), settings: settings, permit: permit)
        try store.record(.text("second"), app: nil, now: now.addingTimeInterval(2), settings: settings, permit: permit)
        let current = try store.rows(now: now.addingTimeInterval(3), settings: settings, permit: permit)
        #expect(current.map(\.preview) == ["keep", "second"])
        settings.retentionHours = 1
        let later = now.addingTimeInterval(4000)
        let remaining = try store.rows(now: later, settings: settings, permit: permit)
        #expect(remaining.map(\.preview) == ["keep"])
        let pin = try #require(remaining.first)
        try store.edit(pin.id, .pin, now: later, settings: settings, permit: permit)
        #expect(try store.rows(now: later, settings: settings, permit: permit).isEmpty)
    }

    @Test func pinnedCapsAndTotalBudget() throws {
        let now = Date(), settings = ClipboardSettings.authorized
        var row = ClipRow(clip: .text("fixture"), encoded: Data("fixture".utf8), app: nil, now: now, settings: settings)
        row.pinned = true
        #expect(throws: ClipboardFailure.pinLimit) { try ClipRow.retained(Array(repeating: row, count: 51), now: now, settings: settings) }
        row.bytes = 8 * 1024 * 1024
        #expect(throws: ClipboardFailure.pinSize) { try ClipRow.retained(Array(repeating: row, count: 17), now: now, settings: settings) }
        row.pinned = false
        #expect(try ClipRow.retained(Array(repeating: row, count: 34), now: now, settings: settings).count == 32)
    }

    @Test func invalidationImmediatelyBeforeCommitRollsBack() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let permit = fixture.gate.issue()
        let store = fixture.store
        let settings = ClipboardSettings.authorized
        try store.record(.text("fixture"), app: nil, now: .now, settings: settings, permit: permit)
        let row = try #require(store.rows(now: .now, settings: settings, permit: permit).first)
        let db = try ClipDatabase(url: fixture.path.appending(path: "history.sqlite"), key: fixture.keys.key(.history, create: false))
        #expect(throws: ClipboardFailure.revoked) {
            try db.run(permit: permit) { connection in
                try connection.remove(row.id)
                fixture.gate.invalidate()
            }
        }
        #expect(try store.item(row.id, now: .now, permit: fixture.gate.issue()) == .text("fixture"))
    }
}

extension ClipboardStoreTests {
    @Test func anInterruptedStopCannotRestoreOldAcknowledgment() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let permit = fixture.gate.issue()
        try store.save(.authorized, permit: permit)
        #expect(try store.loadSettings(permit: permit).enabled)
        try Data().write(to: fixture.path.appending(path: "settings.pending"))
        #expect(try !store.loadSettings(permit: permit).enabled)
        try store.save(.authorized, permit: permit)
        #expect(try store.loadSettings(permit: permit).enabled)
    }
}

extension ClipboardStoreTests {
    @Test func loginKeychainQueriesUseNoSyncOrDataProtectionOnlyAttributes() throws {
        let service = "NotchClipboardTests." + UUID().uuidString
        let adapter = ClipboardKeychain(service: service)
        for account in [ClipboardKey.history, .settings] {
            let request = adapter.query(account)
            #expect(request[kSecAttrService as String] as? String == service)
            #expect(request[kSecAttrAccount as String] as? String == account.rawValue)
            #expect(request[kSecAttrSynchronizable as String] as? Bool == false)
            #expect(request[kSecAttrAccessible as String] == nil)
            #expect(request[kSecUseDataProtectionKeychain as String] == nil)
            let context = try #require(request[kSecUseAuthenticationContext as String] as? LAContext)
            #expect(context.interactionNotAllowed)
        }
    }
}
