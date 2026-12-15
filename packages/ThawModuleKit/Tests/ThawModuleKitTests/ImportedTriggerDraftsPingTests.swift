//
//  ImportedTriggerDraftsPingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("Imported trigger drafts ping")
struct ImportedTriggerDraftsPingTests {
    @Test("The name is scoped to its host, so two builds don't hear each other, and is pinned")
    func nameIsScopedToTheHost() {
        let dev = ImportedTriggerDraftsPing.notificationName(hostBundleIdentifier: "com.amanthanvi.rebrab.dev")
        let release = ImportedTriggerDraftsPing.notificationName(hostBundleIdentifier: "com.amanthanvi.rebrab")
        #expect(dev.rawValue == "com.amanthanvi.rebrab.dev.module.triggers.drafts")
        #expect(release.rawValue == "com.amanthanvi.rebrab.module.triggers.drafts")
        #expect(dev != release)
    }

    @Test("The observer calls its handler for this Rebrab's ping with any content or none, and not for another's")
    func observerHearsOnlyItsHost() async throws {
        let center = NotificationCenter()
        let heard = Counter()
        let token = ImportedTriggerDraftsPing.observe(hostBundleIdentifier: "com.example.rebrab", center: center, queue: nil) { heard.bump() }
        defer { center.removeObserver(token) }
        let name = ImportedTriggerDraftsPing.notificationName(hostBundleIdentifier: "com.example.rebrab")
        center.post(name: name, object: nil)
        center.post(name: name, object: "anything", userInfo: ["drafts": "not read"])
        center.post(name: ImportedTriggerDraftsPing.notificationName(hostBundleIdentifier: "com.example.other"), object: nil)
        center.post(name: Notification.Name("com.example.rebrab.module.triggers.draft"), object: nil)
        #expect(heard.value == 2)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func bump() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }
}
