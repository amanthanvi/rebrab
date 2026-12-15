//
//  ProfileManifestLocation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

nonisolated enum ProfileManifestLocation {
    static func ensureDirectoryExists(_ directory: URL, log: DiagLog) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            log.error("Failed to create profiles directory: \(DiagnosticLogger.errorCode(error))")
        }
    }

    /// A failed read can mean a dangling link. A successful listing must establish that there is no manifest
    /// or existing profile file to recover before an empty manifest can replace it.
    static func isFirstRun(after error: Error, manifest: URL) -> Bool {
        let fileError = error as NSError
        guard fileError.domain == NSCocoaErrorDomain, fileError.code == CocoaError.fileReadNoSuchFile.rawValue,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: manifest.deletingLastPathComponent().path),
              !entries.contains(manifest.lastPathComponent)
        else { return false }
        return !entries.contains { name in
            let file = name as NSString
            return file.pathExtension == "json" && UUID(uuidString: file.deletingPathExtension) != nil
        }
    }
}
