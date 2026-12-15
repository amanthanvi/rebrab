//
//  ProfileApplyTestInput.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import Thaw

extension ProfileApplication.TestInput {
    /// Lets an arrangement apply through in a hosted test, which has no layout engine to pass the preflight and saves no
    /// backups of its own (PRF-019): no refusal, the production backup saved in folder, and verdict as the verifier's answer.
    static func admitting(backupsIn folder: URL, verdict: ProfileApplyResult.LayoutVerdict = .applied(limits: [])) -> Self {
        Self(preflight: { nil }, backupFolder: folder, verify: { verdict })
    }

    /// The production capture runs and finds no drawn bar, so the before-apply backup reports an unreadable bar.
    static func unreadableBar(in folder: URL, preflight: @escaping () -> ProfileApplyResult.Refusal? = { nil }) -> Self {
        Self(preflight: preflight, backupFolder: folder, places: { _ in nil }, seed: nil)
    }

    /// The production save fails: the folder it is given is a file.
    static func failingBackup(in folder: URL, preflight: @escaping () -> ProfileApplyResult.Refusal? = { nil }) throws -> Self {
        let file = folder.appending(path: "not-a-folder-\(UUID().uuidString.prefix(8))")
        try Data().write(to: file)
        return Self(preflight: preflight, backupFolder: file)
    }
}
