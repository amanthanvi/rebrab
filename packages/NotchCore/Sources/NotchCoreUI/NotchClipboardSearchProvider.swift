//
//  NotchClipboardSearchProvider.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// A PID alone may be reused between opening Search and pressing Return.
public struct NotchPasteTarget: Equatable, Sendable {
    public let pid: pid_t
    public let launched: Date

    public init?(application: NSRunningApplication?) {
        guard let application, !application.isTerminated,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let date = application.launchDate else { return nil }
        self.init(pid: application.processIdentifier, launched: date)
    }

    public init(pid: pid_t, launched: Date) {
        self.pid = pid
        self.launched = launched
    }
}

public enum NotchClipboardEdit: Sendable {
    case togglePin, delete
}

/// New one-use identifiers for the same filtered publication after a successful edit.
public struct NotchClipboardUpdate {
    public let results: [NotchSearchResult]
    public let selection: String?

    public init(results: [NotchSearchResult], selection: String?) {
        self.results = results
        self.selection = selection
    }
}

/// Only this protected scope has a separate Return action. Selecting or
/// double-clicking a result never sends it to the previous app.
@MainActor
public protocol NotchClipboardSearchProvider: NotchExplicitSearchProvider {
    func isPinned(_ result: NotchSearchResult) -> Bool
    func edit(_ result: NotchSearchResult, change: NotchClipboardEdit) -> NotchClipboardUpdate?

    /// After preflight, dismiss synchronously checks the exact selection and closes
    /// the panel. A refusal forbids both the temporary clipboard write and the key.
    func paste(_ stamp: String, into target: NotchPasteTarget, dismiss: @escaping @MainActor () -> Bool) async -> Bool
}
