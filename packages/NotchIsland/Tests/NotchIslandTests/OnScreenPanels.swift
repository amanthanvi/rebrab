//
//  OnScreenPanels.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import NotchIsland
import SwiftUI
import Testing

/// Hands the screen to one suite at a time.
actor OnScreenPanelsGate {
    static let shared = OnScreenPanelsGate()

    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard isHeld else {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Runs a suite that puts panels on screen while no other such suite runs. The process has one key window, and a
/// tray opened on purpose makes its panel key: each suite here is serialized within itself, but suites run in
/// parallel, and on CI IslandHUDAdmissionTests' trayAndBlocks opened a tray while IslandControllerTests'
/// deliberateCloseRetracts waited for its own to settle, which then found its panel no longer key. The whole suite
/// holds the gate, so its own tests run inside one hold.
nonisolated struct OnScreenPanelsTrait: SuiteTrait, TestScoping {
    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        let gate = OnScreenPanelsGate.shared
        await gate.acquire()
        do {
            try await function()
        } catch {
            await gate.release()
            throw error
        }
        await gate.release()
    }
}

extension Trait where Self == OnScreenPanelsTrait {
    /// Runs the suite while no other suite with this trait runs.
    static var onScreenPanels: Self {
        Self()
    }
}

extension IslandContent {
    /// No pages, and a plain white view for every activity.
    @MainActor static var placeholder: IslandContent {
        IslandContent(
            compactView: { _, _ in AnyView(Color.white) },
            bannerView: { _ in AnyView(Color.white) },
            pages: { [] },
            defaultPage: { nil },
            emptyTrayMessage: "Empty",
            accessibilityLabel: "Tray"
        )
    }
}

@Suite("The on-screen gate")
struct OnScreenPanelsGateTests {
    @Test("A second holder waits until the first lets go")
    func oneAtATime() async {
        let gate = OnScreenPanelsGate()
        await gate.acquire()
        let order = Order()
        let second = Task {
            await gate.acquire()
            await order.note("second")
            await gate.release()
        }
        try? await Task.sleep(for: .milliseconds(100))
        await order.note("first releases")
        await gate.release()
        await second.value
        #expect(await order.events == ["first releases", "second"])
    }

    actor Order {
        var events: [String] = []
        func note(_ event: String) { events.append(event) }
    }
}
