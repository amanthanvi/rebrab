//
//  WidgetsRunActionLaunchArgument.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os
import ThawModuleKit

/// Debug only: `-RebrabWidgetsRunActionOnStart <widget id>/<entry id>` on this app's own launch is handed to the Widgets
/// module, once, when the module first starts, and the module runs that one menu entry's action if it is one of a few
/// harmless kinds (the module holds that list). It lets a live check run an action without pressing a widget's item,
/// which on a full bar sits in macOS's overflow. Only whoever launches Rebrab can give it, as with the other `-Rebrab…`
/// testing arguments, and nothing is written anywhere. A Release build passes nothing.
nonisolated enum WidgetsRunActionLaunchArgument {
    static let name = "-RebrabWidgetsRunActionOnStart"

    private static let passed = OSAllocatedUnfairLock(initialState: false)

    /// The arguments to hand the module: the flag and its value on the Widgets module's first start, and nothing for any
    /// other module, after the first start, without the flag, or in a Release build.
    static func arguments(forWidgetsModule isWidgets: Bool, hostArguments: [String], alreadyPassed: Bool) -> [String] {
        #if DEBUG
            guard isWidgets, !alreadyPassed, let value = TestingLaunchOptions.value(after: name, in: hostArguments) else { return [] }
            return [name, value]
        #else
            return []
        #endif
    }

    /// What to pass when starting the module at `url`, giving the value out at most once for each run of this app.
    static func forLaunch(of url: URL, hostArguments: [String] = ProcessInfo.processInfo.arguments) -> [String] {
        let identifier = Bundle(url: url)?.infoDictionary?[ModuleManifest.identifierKey] as? String
        guard identifier == ModuleIdentifier.widgets.rawValue else { return [] }
        return passed.withLock { alreadyPassed in
            let result = arguments(forWidgetsModule: true, hostArguments: hostArguments, alreadyPassed: alreadyPassed)
            if !result.isEmpty { alreadyPassed = true }
            return result
        }
    }
}
