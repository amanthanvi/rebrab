//
//  UpdateWindowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import Testing
@testable import Thaw

@MainActor
@Suite("Software update window", .serialized)
struct UpdateWindowTests {
    /// Render without presenting a panel or contacting the network.
    private func pixels(_ center: UpdateCenter) throws -> Data {
        let view = UpdateView(center: center).frame(width: 540, height: 435)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == 540 && image.height == 435)
        return try #require(image.dataProvider?.data) as Data
    }

    @Test("Checking, release notes, downloading and refusal each draw a distinct result", .requiresDrawing)
    func updateResults() async throws {
        let name = ScratchDefaults.name("UpdateWindowTests")
        let store = try #require(UserDefaults(suiteName: name))
        defer { ScratchDefaults.remove(name) }
        let release = try #require(try UpdateFixture.latest([UpdateFixture.release("2.0.0-beta.1", preview: true)], channel: .includingPreviews))
        let center = UpdateCenter(
            store: store,
            installed: "1.1.0",
            discover: { _, channel in channel == .stableOnly ? nil : release },
            prepare: { _, _ in throw UpdateFailure.verification }
        )
        defer { center.stop() }
        let initial = try pixels(center)
        await center.check()?.value
        let current = try pixels(center)
        #expect(initial != current)
        center.select(.includingPreviews)
        let check = try #require(center.check())
        let searching = try pixels(center)
        await check.value
        let available = try pixels(center)
        #expect(current != available)
        #expect(searching != available)
        let request = try #require(center.download(release, to: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        let downloading = try pixels(center)
        await request.value
        #expect(center.state == .failed(.verification))
        let failed = try pixels(center)
        #expect(available != downloading)
        #expect(failed != available && failed != downloading)
    }
}
