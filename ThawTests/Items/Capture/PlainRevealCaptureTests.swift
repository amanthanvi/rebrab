//
//  PlainRevealCaptureTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import os.lock
import Testing
@testable import Thaw
@testable import ThawCapture

/// Revealing a hidden section on the bar starts a picture pass, though no Rebrab surface may be open to show the pictures.
@MainActor
@Suite("A picture pass with no surface open")
struct PlainRevealCaptureTests {
    /// The pass asks for a ticket from each source, and after a miss of the bar's window or strip whether captures run at
    /// all. With a surface open the grant reads as revoked, so that the pass is refused there too and takes no picture.
    @Test("With no surface open every source is refused without reading the Screen Recording grant; with one, it's read as before", arguments: [(false, 0), (true, 5)])
    func reads(surfaceOpen: Bool, expected: Int) async throws {
        let ui = OSAllocatedUnfairLock(initialState: CaptureUIState())
        ui.withLock { $0.setActive(surfaceOpen) }
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.status"), title: "Status", instanceIndex: 0),
            windowID: 101, ownerPID: 999_991, sourcePID: 999_991,
            bounds: CGRect(x: 1000, y: 4.5, width: 24, height: 24), title: "Status", isOnScreen: true
        )
        let reader = LiveCapturesReader(geometry: CaptureFixture(hosting: nil, strip: nil, items: [item]))
        let cache = MenuBarItemImageCache(screenIsLocked: { false })

        try await ScreenCapture.$captureUIState.withValue(ui) {
            try await ScreenCapture.$preflightSeenTrue.withValue(OSAllocatedUnfairLock(initialState: true)) {
                try await ScreenCapture.$screenRecordingGrantOverride.withValue(true) {
                    try await ScreenCapture.$preflightOverride.withValue({
                        reads.withLock { $0 += 1 }
                        return !surfaceOpen
                    }, operation: {
                        // A broken gate must fail here, never reach a real capture (which could raise the prompt).
                        try #require(ScreenCapture.captureUITicket() == nil)
                        reads.withLock { $0 = 0 }
                        let pass = await cache.boundsCropper.crop(
                            .init(items: [(item: item, bounds: item.bounds)], displayID: CGMainDisplayID()), using: reader, skipping: { _ in false }
                        )
                        #expect(pass.captured.isEmpty && pass.unreadable.isEmpty, "refused, which isn't a failed read")
                        #expect(reader.asked.withLock { $0 } == [.hosting, .barWindow, .strip])
                        #expect(reads.withLock { $0 } == expected)
                    })
                }
            }
        }
    }
}

/// Scripted geometry with the app's own captures.
private nonisolated struct LiveCapturesReader: MenuBarCaptureReading {
    let geometry: CaptureFixture
    let live = LiveMenuBarCaptureReader()
    let asked = OSAllocatedUnfairLock(initialState: [CaptureFixture.Source]())

    func captureBand(displayID: CGDirectDisplayID) async -> (frame: CGRect, menuMaxX: CGFloat?) { await geometry.captureBand(displayID: displayID) }
    func displayBounds() -> [CGRect] { geometry.displays }
    func overflowBounds(displayID _: CGDirectDisplayID) async -> [CGRect] { [] }
    func menuBarItems(displayID: CGDirectDisplayID) async -> [MenuBarItem] { await geometry.menuBarItems(displayID: displayID) }
    func liveBounds(for candidates: [(item: MenuBarItem, bounds: CGRect)]) async -> (bounds: [String: CGRect], ambiguous: Set<String>) {
        await geometry.liveBounds(for: candidates)
    }

    func hostingCapture(displayID: CGDirectDisplayID) async -> ScreenCapture.MenuBarHostingCapture? {
        asked.withLock { $0.append(.hosting) }
        return await live.hostingCapture(displayID: displayID)
    }

    func barWindowCapture(ownerPID _: pid_t, displayID _: CGDirectDisplayID) async -> ScreenCapture.MenuBarHostingCapture? {
        asked.withLock { $0.append(.barWindow) }
        return await ScreenCapture.captureOwnerBarWindow(windowID: 1, frame: CGRect(x: 0, y: 0, width: 1470, height: 33))
    }

    func displayStripCapture(displayID: CGDirectDisplayID) async -> ScreenCapture.MenuBarHostingCapture? {
        asked.withLock { $0.append(.strip) }
        return await live.displayStripCapture(displayID: displayID)
    }
}
