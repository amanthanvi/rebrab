//
//  ProfileManager+ImportFile.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import Thaw

@MainActor
extension ProfileManager {
    /// Imports a file the way the page does: read no further than the cap, then handed over as contents.
    @discardableResult
    func importProfile(from url: URL) throws -> ProfileImportResult {
        try requireWritableManifest()
        return try importProfile(fromContents: ProfileImportPolicy.read(url))
    }
}
