//
//  PermissionWatchSourceScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// The permission watch reads and never asks (ONB-016, T3): its file names the two preflight reads and none of the calls
/// that request a permission, probe ScreenCaptureKit or open System Settings; AXHelpers' read defaults to no prompt; and
/// the two permissions' own checks neither prompt nor wait. After `UnderTheNotchSourceScanTests`.
@Suite("Permission watch: source scan")
struct PermissionWatchSourceScanTests {
    static let watchFile = "Thaw/System/Permissions/PermissionWatch.swift"

    /// What the watch must read with: the two preflight-only calls, Accessibility's with its prompt off.
    static let requiredTokens = [
        #"AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": false] as CFDictionary)"#,
        "CGPreflightScreenCaptureAccess()",
    ]

    static let forbiddenTokens = [
        // Requests and probes.
        // Split, so ThawCapture's own scan (CaptureScopeGuardTests) doesn't take this list for a capture.
        "refreshPermissionsState", "refreshStatus", "SCShareableContent", "SCStream", "SCScreenshot" + "Manager",
        "CGRequestScreenCaptureAccess", "requestPermissions", "performRequest", "IOHIDRequestAccess",
        "UNUserNotificationCenter", "prompt: true", #""AXTrustedCheckOptionPrompt": true"#, "kAXTrustedCheckOptionPrompt",
        // System Settings.
        "openSettingsPane", "NSWorkspace",
    ]

    private static var repositoryRoot: URL {
        // ThawTests/System/Permissions/<this file> -> repository root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func source(_ path: String) throws -> String {
        let url = repositoryRoot.appendingPathComponent(path)
        try #require(FileManager.default.fileExists(atPath: url.path), "\(path) is missing")
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(source.count > 200, "\(path) is empty")
        return source
    }

    static func violations(in source: String) -> [String] {
        forbiddenTokens.filter(source.contains) + requiredTokens.filter { !source.contains($0) }.map { "missing \($0)" }
    }

    /// The body of the `check:` closure in the named Permission subclass's initializer.
    static func checkClosure(of className: String, in source: String) throws -> Substring {
        let type = try #require(source.range(of: "final class \(className)"), "\(className) is missing")
        let start = try #require(source.range(of: "check: ", range: type.upperBound ..< source.endIndex))
        let end = try #require(source.range(of: "\n            },", range: start.upperBound ..< source.endIndex))
        return source[start.upperBound ..< end.lowerBound]
    }

    @Test("The watch reads with the two preflight calls and names none of the calls that ask")
    func watchIsClean() throws {
        let found = try Self.violations(in: Self.source(Self.watchFile))
        #expect(found.isEmpty, "\(Self.watchFile): \(found)")
    }

    @Test("AXHelpers' trust read defaults to no prompt")
    func axHelpersDefault() throws {
        #expect(try Self.source("Thaw/Utilities/AXHelpers.swift").contains("static func isProcessTrusted(prompt: Bool = false) -> Bool"))
    }

    @Test("Accessibility's and Screen Recording's own checks neither prompt nor wait", arguments: ["AccessibilityPermission", "ScreenRecordingPermission"])
    func permissionChecks(className: String) throws {
        let check = try Self.checkClosure(of: className, in: Self.source("Thaw/System/Permissions/Permission.swift"))
        #expect(!check.isEmpty)
        #expect(!check.contains("prompt: true") && !check.contains("await"), "\(className): \(check)")
    }

    @Test("The scan itself catches each forbidden token and each missing read")
    func theScanCatches() {
        let clean = Self.requiredTokens.joined(separator: "\n")
        #expect(Self.violations(in: clean).isEmpty)
        for token in Self.forbiddenTokens {
            #expect(Self.violations(in: clean + "\n" + token).contains(token), "\(token)")
        }
        for token in Self.requiredTokens {
            #expect(Self.violations(in: clean.replacingOccurrences(of: token, with: "")) == ["missing \(token)"])
        }
    }
}
