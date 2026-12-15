//
//  PublisherAfterStoredTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import Testing
@testable import Thaw

/// The menu bar overlay rebuilds its glass and material surfaces from properties that send through
/// @Published. Read straight from the sink they still hold the previous look, which is why Use Classic
/// Look, or any switch to Glass or Material, showed on the bar only at the next edit.
@MainActor
@Suite("Reading a @Published property after it is stored")
struct PublisherAfterStoredTests {
    private final class Look {
        @Published var kind = "solid"
    }

    /// Lets the main queue run what it has queued.
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test("A sink that reads the property sees the value before the change")
    func directReadIsStale() {
        let look = Look()
        var seen: [String] = []
        let subscription = look.$kind.dropFirst().sink { _ in seen.append(look.kind) }
        look.kind = "material"
        #expect(seen == ["solid"])
        subscription.cancel()
    }

    @Test("After afterStored, the sink reads the value just set")
    func afterStoredReadsTheNewValue() async {
        let look = Look()
        var seen: [String] = []
        let subscription = look.$kind.dropFirst().afterStored().sink { _ in seen.append(look.kind) }
        look.kind = "material"
        await drainMainQueue()
        look.kind = "glass"
        await drainMainQueue()
        #expect(seen == ["material", "glass"])
        subscription.cancel()
    }

    @Test("Two changes before the main queue runs both read the last one, so the surface ends on the latest look")
    func twoChangesReadTheLatest() async {
        let look = Look()
        var seen: [String] = []
        let subscription = look.$kind.dropFirst().afterStored().sink { _ in seen.append(look.kind) }
        look.kind = "material"
        look.kind = "glass"
        await drainMainQueue()
        #expect(seen == ["glass", "glass"])
        subscription.cancel()
    }
}
