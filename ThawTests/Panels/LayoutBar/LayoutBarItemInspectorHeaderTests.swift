//
//  LayoutBarItemInspectorHeaderTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI
import Testing
@testable import Thaw

/// The inspector's header glyph and its warning for system modules, rendered off screen.
@MainActor
@Suite("Layout bar inspector header and module warning", .serialized, .scratchDefaults)
struct LayoutBarItemInspectorHeaderTests {
    private typealias World = LayoutEditorWorld
    private static let size = CGSize(width: 268, height: 400)

    private func render(_ item: MenuBarItem, world: World) -> OffscreenRender<LayoutBarItemInspector> {
        OffscreenRender(
            LayoutBarItemInspector(item: item, section: .visible, orderedItems: [item], appState: world.appState) {},
            size: Self.size
        )
    }

    private static func capture() throws -> MenuBarItemGlyphCapture {
        let context = try #require(CGContext(
            data: nil, width: 60, height: 36, bitsPerComponent: 8, bytesPerRow: 60 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 36))
        return try MenuBarItemGlyphCapture(cgImage: #require(context.makeImage()), scale: 2)
    }

    @Test("A Layout badge sits beside a capture and follows its tile into a drag, independently of the Bar")
    func layoutBadge() throws {
        let world = World()
        let app = world.appState
        let alpha = World.item("Alpha")
        try app.imageCache.setCapture(Self.capture(), for: alpha.tag)
        defer { app.imageCache.removeCapture(for: alpha.tag) }
        let plain = LayoutBarItemView.renderedTile(for: alpha, in: .visible, appState: app)
        #expect(plain.size.width == 30)
        #expect(!app.settings.layout.showAppIconsInLayout)
        app.settings.layout.showAppIconsInLayout = true
        let badged = LayoutBarItemView.renderedTile(for: alpha, in: .visible, appState: app)
        #expect(badged.size.width == plain.size.width + ThawBarAppIconBadge.side + ThawBarAppIconBadge.spacing)
        #expect(badged.size.height == plain.size.height)
        #expect(LayoutBarItemView.renderedTile(for: alpha, in: .visible, appState: app, includesLayoutBadge: false).size == plain.size)
        #expect(!app.settings.thawBar.showAppIconsInThawBar)
        let tile = LayoutBarItemView(appState: app, item: alpha)
        #expect(tile.frame.width == badged.size.width)
        #expect(tile.draggingImage()?.size == badged.size)
        app.settings.layout.alwaysUseAppIconForMenuBarItems = true
        let fallback = LayoutBarItemView.renderedTile(for: alpha, in: .visible, appState: app)
        #expect(fallback.size.width == alpha.bounds.width, "a fallback app icon is never duplicated")
    }

    @Test("The header shows the item's capture in place of its app icon", .requiresDrawing)
    func headerUsesTheCapture() throws {
        let world = World()
        let alpha = World.item("Alpha")
        let iconOnly = try render(alpha, world: world).pixels()
        try world.appState.imageCache.setCapture(Self.capture(), for: alpha.tag)
        defer { world.appState.imageCache.removeCapture(for: alpha.tag) }
        let captured = try render(alpha, world: world).pixels()
        #expect(captured != iconOnly)
    }

    @Test("Without a module catalog no Control Center item warns about its System Settings switch")
    func noModuleCatalogNoWarning() {
        let module = World.item(MenuBarItemTag(namespace: .string("com.apple.controlcenter"), title: "com.apple.menuextra.wifi", instanceIndex: 0))
        #expect(MenuBarModuleDirectoryProvider.current.governableMenuExtraTitle(forItemIdentifier: module.uniqueIdentifier) == nil)
        let app = World.item(MenuBarItemTag(namespace: .string("com.apple.controlcenter"), title: "com.apple.menuextra.thawtest", instanceIndex: 0))

        let world = World()
        let moduleHeight = render(module, world: world).host.fittingSize.height
        let plain = render(app, world: world).host.fittingSize.height
        #expect(moduleHeight == plain, "no warning lines are added below the facts")
    }

    @Test("A picked image is drawn 18 points tall at its own aspect ratio, and an empty one as a square")
    func pickedImageSize() {
        #expect(ItemIconPickerView.menuBarSize(for: CGSize(width: 512, height: 256)) == CGSize(width: 32, height: 16))
        #expect(ItemIconPickerView.menuBarSize(for: CGSize(width: 9, height: 9)) == CGSize(width: 16, height: 16))
        #expect(ItemIconPickerView.menuBarSize(for: CGSize(width: 40, height: 0)) == CGSize(width: 16, height: 16))
    }
}
