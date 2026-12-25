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

    /// What to pass when starting the module at `url`: the flag and its value for the Widgets module, at most once for each
    /// run of this app, and nothing for any other module, without the flag, or in a Release build.
    static func forLaunch(of url: URL, hostArguments: [String] = ProcessInfo.processInfo.arguments) -> [String] {
        #if DEBUG
            let identifier = Bundle(url: url)?.infoDictionary?[ModuleManifest.identifierKey] as? String
            guard identifier == ModuleIdentifier.widgets.rawValue,
                  let value = TestingLaunchOptions.value(after: name, in: hostArguments)
            else { return [] }
            return passed.withLock { alreadyPassed in
                guard !alreadyPassed else { return [] }
                alreadyPassed = true
                return [name, value]
            }
        #else
            return []
        #endif
    }
}
