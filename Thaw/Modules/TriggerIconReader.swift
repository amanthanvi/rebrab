//
//  TriggerIconReader.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CryptoKit
import MenuBarModel
import ThawCapture
import ThawModuleKit

/// The Screen Recording grant, read live for a sample. Once it's given, macOS checks the app's signature again at every
/// read, which takes about 12 ms, so it's read off the main thread: one at a time, and never for a sample already stopped.
actor TriggerIconGrant {
    private let read: @Sendable () -> Bool

    init(read: @escaping @Sendable () -> Bool = { ScreenCapture.checkPermissions(logs: false) }) {
        self.read = read
    }

    func isGranted() -> Bool {
        !Task.isCancelled && read()
    }
}

/// Read only the requested, currently drawn items. A cache hit could be a disk thumbnail,
/// so each sample needs a fresh crop and the same layout and display checks as the cache.
/// Sampling never opens a section or prompts for permission.
@MainActor
enum TriggerIconReader {
    static func read(_ ids: [String]) async -> [Data?] {
        let missing = [Data?](repeating: nil, count: ids.count)
        guard let app = ProfileSwitchAnnouncer.triggerMenuBar?.appState,
              let display = app.itemManager.itemDisplayID, await mayRead(app, display: display) else { return missing }
        let selected = targets(ids, in: app)
        guard !selected.isEmpty else { return missing }
        let cache = app.imageCache
        let admission = CapturePublicationPolicy.admit(layout: app.itemManager.layoutPublication, displayID: display)
        guard !cache.prewarmSlot.standsDown("trigger icon"),
              cache.publicationRejection(of: admission, appState: app, ignoreRecentMove: false) == nil else { return missing }
        let items = Array(selected.values)
        let owners = MenuBarItemImageCache.captureGeometryOwners(
            for: items, knownItems: app.itemManager.managedItems, recentItems: app.itemManager.onScreenItemSnapshot.items
        )
        // A ticket is needed when no capture window is open. Scope it to this read,
        // including cancellation. A rule never keeps the capture service alive between reads.
        app.navigationState.beginBackgroundCapture()
        defer { app.navigationState.endBackgroundCapture() }
        let start = ContinuousClock.now
        let pass = await cache.captureImages(
            of: items,
            scale: NSScreen.screen(for: display)?.backingScaleFactor ?? 1,
            appState: app,
            freshBounds: true,
            concealedIdentifiers: app.menuBarManager.sectionController.effectivelyConcealedIdentifiers,
            geometryOwners: owners,
            seatsOnDrawnBar: true
        )
        guard !Task.isCancelled, await mayRead(app, display: display), start.duration(to: .now) <= .seconds(5),
              cache.publicationRejection(of: admission, appState: app, ignoreRecentMove: false) == nil else { return missing }
        let current = targets(ids, in: app)
        return ids.map { id in
            guard let tag = selected[id]?.tag, current[id]?.tag == tag, let image = pass.captured[tag] else { return nil }
            return fingerprint(image)
        }
    }

    private static let grant = TriggerIconGrant()

    private static func mayRead(_ app: AppState, display: CGDirectDisplayID) async -> Bool {
        await mayRead(
            grant: grant,
            isWanted: {
                !Task.isCancelled && app.moduleHost.isEnabled(.triggers) && !app.menuBarManager.isZenModeActive
                    && app.isPermissionGranted(.accessibility) && app.isPermissionGranted(.screenRecording)
                    && !app.imageCache.skipCaptureWhileScreenLocked("trigger icon")
                    && CGDisplayIsAsleep(display) == 0
            },
            isBarOnScreen: { MenuBarItemImageCache.isMenuBarOnScreen(displayID: display) }
        )
    }

    /// Asks isWanted again after the grant's read. While it's out, the rule can change, which cancels this sample, or be
    /// switched off, and the app can go into Zen; the late answer is then dropped.
    static func mayRead(grant: TriggerIconGrant, isWanted: () -> Bool, isBarOnScreen: () -> Bool) async -> Bool {
        guard isWanted(), await grant.isGranted(), isWanted() else { return false }
        return isBarOnScreen()
    }

    private static func targets(_ ids: [String], in app: AppState) -> [String: MenuBarItem] {
        let gate = app.menuBarManager.revealGate
        let concealed = app.menuBarManager.sectionController.effectivelyConcealedIdentifiers
        let wanted = Set(ids)
        let matches = app.itemManager.managedItems.filter { wanted.contains($0.uniqueIdentifier) }
        return Dictionary(grouping: matches, by: \.uniqueIdentifier).compactMapValues { group in
            guard group.count == 1, let item = group.first, item.isUserActionable,
                  !concealed.contains(item.uniqueIdentifier), !gate.isScreened(item.uniqueIdentifier),
                  MenuBarItemImageCache.isCapturable(item) else { return nil }
            return item
        }
    }

    /// Normalize the scale and transparent margins before comparing. The short-lived
    /// bitmap stays in the host. Only a fixed-size digest can leave this function.
    static func fingerprint(_ capture: MenuBarItemGlyphCapture) -> Data? {
        guard !capture.isFromEarlierBuild, MenuBarItemImageCache.isTrustedGlyph(capture),
              let image = capture.horizontallyTrimmedCGImage else { return nil }
        let width = 32, height = 24
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return Data(SHA256.hash(data: Data(buffer.map { $0 >> 4 })))
        }
    }
}
