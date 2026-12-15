//
//  TestHostEnvironment.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Whether the process is hosting unit tests, from the variables Xcode sets when it runs them.
/// Signed Release (`com.amanthanvi.rebrab`) ignores inherited XCTest variables; the unsigned
/// isolated test build (`com.amanthanvi.rebrab-test`) and Debug test hosts keep working.
public nonisolated enum TestHostEnvironment {
    public static let releaseBundleIdentifier = "com.amanthanvi.rebrab"
    public static let testBundleIdentifier = "com.amanthanvi.rebrab-test"

    private static let keys = ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]

    public static var currentIsDebugBuild: Bool {
        #if DEBUG
            return true
        #else
            return false
        #endif
    }

    public static func isActive(
        _ environment: [String: String],
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isDebugBuild: Bool = Self.currentIsDebugBuild
    ) -> Bool {
        guard keys.contains(where: { environment[$0] != nil }) else { return false }
        if bundleIdentifier == testBundleIdentifier {
            return true
        }
        if !isDebugBuild || bundleIdentifier == releaseBundleIdentifier {
            return false
        }
        return true
    }
}
