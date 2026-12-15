//
//  ModuleHost+TestStart.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import Thaw

extension ModuleHost {
    /// Starts a fixture by URL. Keep an enabled fixture’s background start free of a redundant settings write.
    func start(_ url: URL, showingWindow: Bool = false) async {
        guard remote() == nil, hostPhase == .active else { return }
        if let identifier = resolveIdentifier(for: url) {
            await requestStart(identifier: identifier, showWindow: showingWindow, enableIfNeeded: !isEnabled(identifier))
            return
        }
        if let existing = unidentifiedBundles[url], existing.verdict != .launch {
            unidentifiedBundles[url] = Module(
                manifest: existing.manifest,
                verdict: existing.verdict,
                state: .refused(existing.verdict),
                notice: existing.notice
            )
            syncDerivedState()
        }
    }
}
