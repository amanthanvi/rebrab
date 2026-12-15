//
//  TestHosting.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Unit tests run inside Thaw itself, so code that would act on the live system checks this first.
nonisolated enum TestHosting {
    static func isActive(
        environment: [String: String],
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isDebugBuild: Bool = TestHostEnvironment.currentIsDebugBuild
    ) -> Bool {
        TestHostEnvironment.isActive(
            environment,
            bundleIdentifier: bundleIdentifier,
            isDebugBuild: isDebugBuild
        )
    }
}
