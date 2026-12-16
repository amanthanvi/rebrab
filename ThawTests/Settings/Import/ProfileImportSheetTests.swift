//
//  ProfileImportSheetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import Thaw

/// What the import sheet says and exposes: the done message names the control that really
/// applies a profile, and each area of the review opens to lines VoiceOver and scripts can read.
@MainActor
@Suite("Import sheet")
struct ProfileImportSheetTests {
    @Test("The done message says where the new profiles are and names the Apply button beside each one")
    func doneMessageNamesTheRealControl() {
        let one = String(ProfileImportSheet.doneMessage(count: 1).characters)
        let two = String(ProfileImportSheet.doneMessage(count: 2).characters)
        #expect(one == "1 profile added to Settings › Profiles. To use one, click Apply beside its name.")
        #expect(two == "2 profiles added to Settings › Profiles. To use one, click Apply beside its name.")
    }

    @Test(
        "The Import button says what it adds, by count: profiles, triggers, or both, and the 0, 1 and 2 cases inflect",
        arguments: [
            (0, 0, "Import 0 profiles from Bartender 7"),
            (1, 0, "Import 1 profile from Bartender 7"),
            (2, 0, "Import 2 profiles from Bartender 7"),
            (0, 1, "Import 1 trigger from Bartender 7"),
            (0, 3, "Import 3 triggers from Bartender 7"),
            (1, 1, "Import 1 profile and 1 trigger from Bartender 7"),
            (2, 3, "Import 2 profiles and 3 triggers from Bartender 7"),
        ] as [(Int, Int, String)]
    )
    func importLabelCounts(profiles: Int, triggers: Int, expected: String) {
        #expect(MenuBarAppImportPreview.importLabel(profiles: profiles, triggers: triggers, source: "Bartender 7") == expected)
    }

    @Test("Pressing an area through Accessibility opens its lines, each one static-text element with its reason", .requiresDrawing)
    func groupLinesAreAccessible() async throws {
        let group = MenuBarAppImportPreview.Group(
            area: .layout,
            imported: [.init(area: .layout, title: .init(id: "source-id", caption: "Visible"), outcome: .imported(note: nil))],
            notImported: [.init(area: .layout, title: .init(id: "source-gap", caption: "Spacer"), outcome: .notImported(reason: Bartender7ImportReason.spacers))]
        )
        let render = OffscreenRender(ProfileImportGroupView(group: group), size: CGSize(width: 480, height: 240))
        let title = "Layout: 1 come in, 1 do not"
        // A line reads as its label ("Imported: …"), with the note or reason as its value.
        func lines() -> [NSObject] {
            render.elements().filter { OffscreenAccessibility.label(of: $0)?.contains("mported: ") == true }
        }
        await render.settle { !render.elements(role: .button, label: title).isEmpty }
        #expect(lines().isEmpty, "the lines start closed")

        try render.press(title)
        await render.settle { lines().count == 2 }
        let shown = lines()
        #expect(shown.map { OffscreenAccessibility.label(of: $0) } == ["Imported: Visible", "Not imported: Spacer"])
        // Without the static-text trait SwiftUI made each line AXUnknown and dropped its value.
        #expect(shown.allSatisfy { OffscreenAccessibility.role(of: $0) == .staticText })
        #expect(shown.last.flatMap { OffscreenAccessibility.string("accessibilityValue", of: $0) } == String(localized: Bartender7ImportReason.spacers.localized))
    }
}
