//
//  InstalledLookupConcurrencyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@testable import Thaw

struct InstalledLookupConcurrencyTests {
    @Test("A burst of refreshes makes at most two blocking checks at a time and returns every result")
    func boundedSignatureChecks() async {
        let active = Mutex((count: 0, peak: 0))
        let lookup = PrivacySettings.InstalledLookup(
            locate: { _ in URL(fileURLWithPath: "/Applications/Fixture.app") },
            identify: { _ in
                active.withLock { state in
                    state.count += 1
                    state.peak = max(state.count, state.peak)
                }
                defer { active.withLock { $0.count -= 1 } }
                Thread.sleep(forTimeInterval: 0.004)
                return SettingsURISender(bundleIdentifier: "com.example.fixture", teamIdentifier: "TEAMA00001", codeHash: nil)
            }
        )
        let count = await withTaskGroup(of: PrivacySettings.InstalledCheck.self) { group in
            for _ in 0 ..< 48 {
                group.addTask { await lookup.check("com.example.fixture", pin: .team("TEAMA00001")) }
            }
            var matches = 0
            for await result in group where result == .matches { matches += 1 }
            return matches
        }
        #expect(count == 48)
        let peak = active.withLock { $0.peak }
        #expect((1 ... 2).contains(peak))
    }
}
