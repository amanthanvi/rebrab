//
//  NotchTrayPageAvailabilityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import NotchCoreUI
import SwiftUI
import Testing

/// A tray page may say which Islands offer it, by surface and display (NS-SURF-019's seam);
/// every other page is offered everywhere, as before.
@MainActor
@Suite("Tray page availability")
struct NotchTrayPageAvailabilityTests {
    private static func page(
        _ id: ModuleID,
        isAvailable: ((NotchSurfaceKind, CGDirectDisplayID?) -> Bool)? = nil
    ) -> NotchTrayPage {
        if let isAvailable {
            return NotchTrayPage(id: id, title: id.rawValue, systemImage: "circle", isAvailable: isAvailable) {
                AnyView(EmptyView())
            }
        }
        return NotchTrayPage(id: id, title: id.rawValue, systemImage: "circle") { AnyView(EmptyView()) }
    }

    private static func ids(_ pages: [NotchTrayPage]) -> [ModuleID] {
        pages.map(\.id)
    }

    @Test("A page that says nothing is offered on every surface and display, in order")
    func defaultIsEverywhere() {
        let pages = [Self.page("a"), Self.page("b"), Self.page("c")]
        for surface in [NotchSurfaceKind.notch, .capsule] {
            for display: CGDirectDisplayID? in [nil, 1, 2] {
                #expect(Self.ids(NotchTrayPage.available(pages, surface: surface, displayID: display)) == ["a", "b", "c"])
            }
        }
    }

    @Test("A page offered only on one display's notch is left out on the capsule, other displays and no display")
    func onlyOneDisplaysNotch() {
        let main: CGDirectDisplayID = 7
        let pages = [
            Self.page("a"),
            Self.page("mainNotch") { surface, display in surface == .notch && display == main },
            Self.page("c"),
        ]
        #expect(Self.ids(NotchTrayPage.available(pages, surface: .notch, displayID: main)) == ["a", "mainNotch", "c"])
        #expect(Self.ids(NotchTrayPage.available(pages, surface: .capsule, displayID: main)) == ["a", "c"])
        #expect(Self.ids(NotchTrayPage.available(pages, surface: .notch, displayID: 8)) == ["a", "c"])
        #expect(Self.ids(NotchTrayPage.available(pages, surface: .notch, displayID: nil)) == ["a", "c"])
    }

    @Test("The closure is asked with the Island's own surface and display")
    func askedWithTheIslandsFacts() {
        var asked: [(NotchSurfaceKind, CGDirectDisplayID?)] = []
        let pages = [Self.page("p") { surface, display in
            asked.append((surface, display))
            return true
        }]
        _ = NotchTrayPage.available(pages, surface: .capsule, displayID: 3)
        #expect(asked.count == 1)
        #expect(asked.first?.0 == .capsule)
        #expect(asked.first?.1 == 3)
    }
}
