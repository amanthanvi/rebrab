//
//  UnderTheNotchSourceScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// NS-SURF-019's page asks for no permission, takes no picture, writes no cache, presses nothing and holds no timer
/// (plan §2, §3, §4, §9). Its named files may not name the APIs that would, nor reach the image cache except through
/// `image(for:)`. After `NetworkAccessInventoryTests`.
@Suite("Under the notch: source scan")
struct UnderTheNotchSourceScanTests {
    /// The page's view, its model and the suite glue that builds it.
    static let pageFiles = [
        "Thaw/Notch/UnderTheNotch/UnderTheNotchPageView.swift",
        "Thaw/Notch/UnderTheNotch/UnderTheNotchRules.swift",
        "Thaw/Notch/UnderTheNotch/NotchSuiteController+UnderTheNotch.swift",
    ]

    static let forbiddenTokens = [
        // Capture and permission.
        "ScreenCapture", "SCShareableContent", "CGRequestScreenCaptureAccess", "refreshPermissionsState", "refreshStatus(",
        "performRequest", "requestPermission", "NotchPermissionAccess.request", "requestPermissions", "permissions.",
        // The cache.
        "prepareForPresentation", "loadFromDiskIfNeeded", "recapture", "captureHiddenItems", "captureImages",
        "captureRevealBatches", "retakePicture", "RecapturePass", "refreshAfterReorder", "saveToDisk", "setCapture",
        "liveCaptureScope", "concealedPrewarm",
        // The controller: the open read copies the answers (refreshAnswers) and never makes the controller look.
        "filteredOverflowState", "unlockingItem", "authorizingMove", "withMoveAuthorization", "presence.refresh(displays:",
        // Presses.
        "AXUIElementPerformAction", "AXUIElement", "AXHelpers", "CGEvent", "pressHostedItem", "clickConcealedItem",
        "pressConcealedItemInPlace", "pressItemViaAccessibility", "ConcealedPress",
        // Timers.
        "Timer", "TimelineView", "CADisplayLink",
        // Logs.
        "logString",
    ]

    /// The image cache only through `image(for:`.
    static let cachePattern = #"imageCache\.(?!image\(for:)"#

    private static var repositoryRoot: URL {
        // ThawTests/Notch/<this file> -> repository root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func violations(in source: String) throws -> [String] {
        var found = forbiddenTokens.filter(source.contains)
        let regex = try NSRegularExpression(pattern: cachePattern)
        if regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil {
            found.append(cachePattern)
        }
        return found
    }

    @Test("Each named page file exists, isn't empty, and names none of the forbidden APIs", arguments: pageFiles)
    func pageFileIsClean(path: String) throws {
        let url = Self.repositoryRoot.appendingPathComponent(path)
        // A missing or empty file would otherwise pass with an empty scan.
        try #require(FileManager.default.fileExists(atPath: url.path), "\(path) is missing")
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(source.count > 200, "\(path) is empty")
        let found = try Self.violations(in: source)
        #expect(found.isEmpty, "\(path): \(found)")
    }

    @Test("The scan itself catches each token and the cache pattern, and allows image(for:)")
    func theScanCatches() throws {
        for token in Self.forbiddenTokens {
            #expect(try Self.violations(in: "let x = \(token)").contains(token), "\(token)")
        }
        #expect(try Self.violations(in: "let x = 1").isEmpty)
        #expect(try Self.violations(in: "appState.imageCache.image(for: tag, onlyIfStable: true)").isEmpty)
        #expect(try Self.violations(in: "appState.imageCache.volatilityIndex") == [Self.cachePattern])
        #expect(try Self.violations(in: "imageCache.images[tag]") == [Self.cachePattern])
    }
}
