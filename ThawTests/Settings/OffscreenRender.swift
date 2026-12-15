//
//  OffscreenRender.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing

extension Data {
    /// Whether any byte is not zero, which for a drawn bitmap means it has something on it.
    ///
    /// Tests ask this of every frame they poll, and a frame that is still blank is scanned to its end.
    /// The test target's code is main-actor by default, so a closure like `contains { $0 != 0 }` runs
    /// its executor check once per byte: a blank 640 by 480 retina frame took the main actor 36 ms to
    /// scan (0.06 ms this way), and a few such polls at once starved the run loop SwiftUI needs to draw the next frame,
    /// so frames stayed blank and every test queued behind them timed out. This compares the bytes
    /// with themselves one place along (all zero exactly when the first is zero and every byte
    /// equals the next), which is one library call, not a loop.
    nonisolated var hasInk: Bool {
        withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return false }
            if base.load(as: UInt8.self) != 0 { return true }
            return memcmp(base, base + 1, bytes.count - 1) != 0
        }
    }

    /// How many bytes are not zero, for comparing how much two frames have drawn. Off the main
    /// actor for the reason given at hasInk.
    nonisolated var inkedByteCount: Int {
        withUnsafeBytes { bytes in bytes.reduce(into: 0) { count, byte in if byte != 0 { count += 1 } } }
    }
}

/// A SwiftUI view hosted in a window that is never shown, so tests can lay it
/// out, draw it into a bitmap and wait for its state changes to apply.
@MainActor
final class OffscreenRender<Content: View> {
    let host: NSHostingView<Content>
    private let window: NSWindow

    init(_ view: Content, size: CGSize) {
        host = NSHostingView(rootView: view)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
    }

    /// The view's pixels as they are drawn now.
    func pixels() throws -> Data {
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let bytes = try #require(bitmap.bitmapData)
        return Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// The view as a PNG, for a screenshot saved by a test.
    func png() throws -> Data {
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// Lets SwiftUI apply pending updates until condition holds, or until
    /// timeout passes. Returns whether it held.
    ///
    /// SwiftUI says nothing when it has applied an update, so this checks
    /// between run-loop turns. The default bound is far past any update, so a
    /// busy machine slows a passing test rather than failing it. CI runs several
    /// test processes at once and a passing page test has taken up to a minute
    /// there, so the bound is two minutes.
    ///
    /// Every check runs on the main actor, as does the work that would make it pass, so the wait
    /// between checks grows from 10 ms to a quarter of a second: a page that is slow to draw is
    /// checked less often, not more, and many pages waiting at once leave the main actor to the one
    /// that is drawing.
    @discardableResult
    func settle(within timeout: Duration = .seconds(120), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var pause = Duration.milliseconds(10)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if condition() {
                return true
            }
            // Never past the deadline, so a wait for something that doesn't happen lasts its timeout.
            try? await Task.sleep(for: min(pause, ContinuousClock.now.duration(to: deadline)))
            pause = min(pause * 2, .milliseconds(250))
        }
        return condition()
    }

    /// Draws the view between run-loop turns until its pixels satisfy condition.
    /// Returns those pixels, so the caller needn't draw again, or nil at timeout.
    func pixels(within timeout: Duration = .seconds(120), until condition: (Data) -> Bool) async -> Data? {
        var matched: Data?
        await settle(within: timeout) {
            guard let drawn = try? self.pixels(), condition(drawn) else { return false }
            matched = drawn
            return true
        }
        return matched
    }
}
