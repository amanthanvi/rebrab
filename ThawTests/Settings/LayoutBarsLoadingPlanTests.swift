//
//  LayoutBarsLoadingPlanTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Full Layout and Simple Mode share the same Accessibility inventory and optional photos.
@MainActor
@Suite("Layout bars loading plan")
struct LayoutBarsLoadingPlanTests {
    static nonisolated let flags = [false, true]

    @MainActor
    private final class Inventory {
        var plan = LayoutBarsLoading.PreloadPlan(hasItems: false, hasAccessibility: true)
        var recording = false
        var listings = 0
        var photos = 0

        func open(startup: Task<Void, Never>? = nil, list: () -> Void = {}) async {
            await LayoutBarsLoading.loadOnce(
                startup: startup,
                plan: { self.plan },
                load: {
                    self.listings += 1
                    list()
                },
                hasScreenRecording: { self.recording },
                capture: { self.photos += 1 }
            )
        }
    }

    @Test("Without Screen Recording, Layout waits for delayed startup items and uses app icons")
    func delayedAccessibilityInventory() async {
        let inventory = Inventory()
        let startup = Task { @MainActor in
            await Task.yield()
            inventory.plan.hasItems = true
        }
        await inventory.open(startup: startup)
        #expect(inventory.plan.hasItems)
        #expect(inventory.listings == 0)
        #expect(inventory.photos == 0)
    }

    @Test("An empty startup inventory gets one more listing, with photos only when allowed", arguments: flags)
    func emptyStartup(recording: Bool) async {
        let inventory = Inventory()
        inventory.recording = recording
        var startupFinished = false
        let startup = Task { @MainActor in
            await Task.yield()
            startupFinished = true
        }
        await inventory.open(startup: startup) {
            #expect(startupFinished)
            inventory.plan.hasItems = true
        }
        #expect(inventory.plan.hasItems)
        #expect(inventory.listings == 1)
        #expect(inventory.photos == (recording ? 1 : 0))
    }

    @Test("A failed listing stops until Try Again starts a fresh attempt")
    func retry() async {
        let inventory = Inventory()
        inventory.recording = true
        let original = inventory.plan
        await inventory.open()
        #expect(inventory.listings == 1)
        #expect(inventory.photos == 0)
        inventory.plan.attempt += 1
        #expect(inventory.plan != original)
        await inventory.open { inventory.plan.hasItems = true }
        #expect(inventory.listings == 2)
        #expect(inventory.photos == 1)
    }

    @Test("Cached items or missing Accessibility skip listing and photos")
    func noWork() async {
        let inventory = Inventory()
        inventory.recording = true
        inventory.plan.hasItems = true
        await inventory.open()
        inventory.plan.hasItems = false
        inventory.plan.hasAccessibility = false
        await inventory.open()
        #expect(inventory.listings == 0)
        #expect(inventory.photos == 0)
    }

    @Test("Losing Accessibility during startup prevents a follow-up listing")
    func revokedAccessibility() async {
        let inventory = Inventory()
        inventory.recording = true
        let startup = Task { @MainActor in inventory.plan.hasAccessibility = false }
        await inventory.open(startup: startup)
        #expect(inventory.listings == 0)
        #expect(inventory.photos == 0)
    }

    @Test("Losing Screen Recording while listing keeps items without requesting photos")
    func revokedRecording() async {
        let inventory = Inventory()
        inventory.recording = true
        await inventory.open {
            inventory.recording = false
            inventory.plan.hasItems = true
        }
        #expect(inventory.plan.hasItems)
        #expect(inventory.photos == 0)
    }

    @Test("Leaving Layout during a listing skips photos")
    func cancelledListing() async {
        let inventory = Inventory()
        inventory.recording = true
        let load = Task { @MainActor in
            await inventory.open {
                inventory.plan.hasItems = true
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await load.value
        #expect(load.isCancelled)
        #expect(inventory.listings == 1)
        #expect(inventory.photos == 0)
    }

    @Test("Closing Layout during startup leaves the shared scan running and requests no follow-up")
    func cancelledStartupWait() async {
        let inventory = Inventory()
        inventory.recording = true
        let startup = Task { @MainActor in await Task.yield() }
        // Join on this actor before the queued startup task can finish.
        let load = Task.immediate { @MainActor in await inventory.open(startup: startup) }
        load.cancel()
        await load.value
        await startup.value
        #expect(!startup.isCancelled)
        #expect(inventory.listings == 0)
        #expect(inventory.photos == 0)
    }
}
