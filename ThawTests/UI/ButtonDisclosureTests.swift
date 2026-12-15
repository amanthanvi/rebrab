//
//  ButtonDisclosureTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import Thaw

/// The disclosure that replaces DisclosureGroup where a press through Accessibility must open it. Inside a grouped
/// Form, as the Shortcuts pane's per-item list sits, a DisclosureGroup's triangle ignored that press.
@MainActor
@Suite("Button disclosure")
struct ButtonDisclosureTests {
    /// The Shortcuts pane's shape: a grouped Form, a section, and the list's disclosure in it.
    private struct InForm: View {
        @State private var isExpanded = false

        var body: some View {
            Form {
                Section("Menu bar items") {
                    ButtonDisclosure(isExpanded: $isExpanded, hint: Text("Lists the rows")) {
                        Text("Open menu bar items")
                    } content: {
                        Text("Row one")
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    @Test("In a grouped Form, a press through Accessibility opens it and its value says so", .requiresDrawing)
    func opensThroughAccessibilityInAForm() async throws {
        let render = OffscreenRender(InForm(), size: CGSize(width: 480, height: 240))
        let title = "Open menu bar items"
        func button() -> NSObject? {
            render.elements(role: .button, label: title).first
        }
        await render.settle { button() != nil }
        let closed = try #require(button())
        #expect(OffscreenAccessibility.string("accessibilityValue", of: closed) == "Collapsed")
        #expect(!render.texts().contains("Row one"), "it starts closed")

        try render.press(title)
        await render.settle { render.texts().contains("Row one") }
        #expect(render.texts().contains("Row one"))
        #expect(button().flatMap { OffscreenAccessibility.string("accessibilityValue", of: $0) } == "Expanded")

        try render.press(title)
        await render.settle { !render.texts().contains("Row one") }
        #expect(!render.texts().contains("Row one"), "a second press closes it")
    }
}
