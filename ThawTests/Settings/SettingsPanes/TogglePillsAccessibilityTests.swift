//
//  TogglePillsAccessibilityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import Thaw
import ThawUI

/// A pill in a pill row is a toggle VoiceOver can press, in a grouped Form as Settings draws it (#356).
///
/// The press here is the one VoiceOver sends (accessibilityPerformPress), on the element SwiftUI builds
/// for the pill. In a grouped Form, ThawUI's ThawTogglePills gives that element no press action, so
/// pressing it does nothing; Rebrab's TogglePills is a plain Button with the toggle trait.
@MainActor
@Suite("Toggle pills: accessibility")
struct TogglePillsAccessibilityTests {
    /// The bound settings, kept outside the view so a press can be seen. Observable, as the app's settings are
    /// (VisibilitySettings), so SwiftUI hears the change a press makes.
    @Observable
    final class Flags {
        var click = false
        var scroll = false
    }

    /// A Settings-style grouped form with one pill row, as Visibility's "Show hidden items on".
    struct Page: View {
        let flags: Flags
        let usesThawUIPills: Bool

        var body: some View {
            ThawForm {
                ThawSection("Reveal hidden items") {
                    if usesThawUIPills {
                        LabeledContent("Show hidden items on") {
                            ThawTogglePills { toggles }
                                .fixedSize()
                        }
                    } else {
                        ToggleButtonRow("Show hidden items on") { toggles }
                    }
                }
            }
        }

        @ViewBuilder private var toggles: some View {
            @Bindable var flags = flags
            Toggle("Click", isOn: $flags.click)
            Toggle("Scroll", isOn: $flags.scroll)
        }
    }

    private func page(_ flags: Flags, usesThawUIPills: Bool = false) -> OffscreenRender<Page> {
        OffscreenRender(Page(flags: flags, usesThawUIPills: usesThawUIPills), size: CGSize(width: 640, height: 240))
    }

    private func pill(_ label: String, on render: OffscreenRender<Page>) -> NSObject? {
        render.elements(role: .checkBox, label: label).first
    }

    private func value(of element: NSObject?) -> Int? {
        element.flatMap { OffscreenAccessibility.object("accessibilityValue", of: $0) as? NSNumber }?.intValue
    }

    @Test("Each pill reads as a toggle with its name, its value following the setting", .requiresDrawing)
    func pillsReadAsToggles() async throws {
        let flags = Flags()
        flags.click = true
        let render = page(flags)
        await render.settle { pill("Scroll", on: render) != nil }
        let click = try #require(pill("Click", on: render))
        let scroll = try #require(pill("Scroll", on: render))
        #expect(OffscreenAccessibility.string("accessibilitySubrole", of: scroll) == NSAccessibility.Subrole.toggle.rawValue)
        #expect(value(of: click) == 1)
        #expect(value(of: scroll) == 0)
    }

    @Test("Pressing a pill as VoiceOver does switches its setting on, and again off, and leaves the others", .requiresDrawing)
    func pressSwitchesThePill() async throws {
        let flags = Flags()
        let render = page(flags)
        await render.settle { pill("Scroll", on: render) != nil }

        OffscreenAccessibility.press(try #require(pill("Scroll", on: render)))
        let on = await render.settle(within: .seconds(10)) { flags.scroll && value(of: pill("Scroll", on: render)) == 1 }
        #expect(on, "after the press: setting \(flags.scroll), value \(String(describing: value(of: pill("Scroll", on: render))))")
        #expect(!flags.click)

        OffscreenAccessibility.press(try #require(pill("Scroll", on: render)))
        let off = await render.settle(within: .seconds(10)) { !flags.scroll && value(of: pill("Scroll", on: render)) == 0 }
        #expect(off, "after the second press: setting \(flags.scroll), value \(String(describing: value(of: pill("Scroll", on: render))))")
    }

    /// The reason Rebrab has its own pills. When ThawUI fixes this, the known issue stops being recorded and
    /// this test fails: then ThawTogglePills can come back (docs/ARCHITECTURE.md, the no_thaw_toggle_pills rule).
    @Test("ThawUI's pills don't answer that press in a grouped Form", .requiresDrawing)
    func thawUIPillsIgnoreThePress() async throws {
        let flags = Flags()
        let render = page(flags, usesThawUIPills: true)
        await render.settle { pill("Scroll", on: render) != nil }
        OffscreenAccessibility.press(try #require(pill("Scroll", on: render)))
        let switched = await render.settle(within: .seconds(5)) { flags.scroll }
        withKnownIssue("ThawUI 1.5.3's ThawTogglePills has no press action in a grouped Form (#356)") {
            #expect(switched)
        }
    }
}
