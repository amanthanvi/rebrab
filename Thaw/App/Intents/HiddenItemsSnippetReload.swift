//
//  HiddenItemsSnippetReload.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// What builds a Hidden items card the system shows again, once what it lists may have changed: a lock switched, a grant
/// given or ended, or a layout commit while a lock is on (MB-SEC-056, 04#1.3). `RevealLockScreening` asks for it.
@MainActor
enum HiddenItemsSnippetReload {
    #if DEBUG
        /// A test's stand-in for the system's reload, so a witness counts reloads without asking App Intents for one.
        @TaskLocal static var reloadForTesting: (@MainActor @Sendable () -> Void)?
    #endif

    static var current: @MainActor @Sendable () -> Void {
        #if DEBUG
            if let reloadForTesting { return reloadForTesting }
        #endif
        return { HiddenMenuBarItemsSnippet.reload() }
    }
}
