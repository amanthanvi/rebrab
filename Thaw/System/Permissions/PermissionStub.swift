//
//  PermissionStub.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Stands in for a permission's system calls, so a preview never checks, prompts or opens System Settings.
struct PermissionStub {
    var check: () -> Bool
    var request: (@escaping @MainActor @Sendable (Bool, Bool) -> Void) -> Void
    /// Stands in for the asynchronous probe; nil, as for previews, has none.
    var asyncCheck: (() async -> Bool)?
    /// Records an opened settings pane; nil opens nothing.
    var openURL: ((URL) -> Void)?
}
