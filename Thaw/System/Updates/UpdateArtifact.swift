//
//  UpdateArtifact.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreServices
import CryptoKit
import Foundation

/// Keep the image out of sight until every check succeeds. The final rename on the chosen
/// volume preserves quarantine and cannot replace an existing file, even after a save dialog.
nonisolated struct UpdateArtifact: Sendable {
    let file: URL
    private let destination: URL

    private init(release: UpdateRelease, destination: URL) throws {
        guard destination.isFileURL, destination.pathExtension == "dmg" else { throw UpdateFailure.save }
        let folder = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destination,
            create: true
        )
        file = folder.appending(path: release.fileName)
        self.destination = destination
    }

    /// The caller must either publish the result or discard it after a stale request.
    @concurrent
    static func prepare(
        _ release: UpdateRelease,
        destination: URL,
        download: @Sendable (UpdateRelease, URL) async throws -> Void = UpdateNetwork.live.download,
        verify: @Sendable (URL, UpdateRelease) async throws -> Void = UpdateVerifier.verify
    ) async throws -> Self {
        let artifact = try Self(release: release, destination: destination)
        let disk = artifact.file
        do {
            try await download(release, disk)
            try Task.checkCancellation()
            try artifact.checkDigest(release)
            try artifact.quarantine(release)
            try await verify(disk, release)
            try Task.checkCancellation()
            try artifact.checkDigest(release)
            return artifact
        } catch {
            artifact.discard()
            throw error
        }
    }

    private func checkDigest(_ release: UpdateRelease) throws {
        let attributes = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              attributes.fileSize == release.size
        else { throw UpdateFailure.verification }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == release.digest else { throw UpdateFailure.verification }
    }

    private func quarantine(_ release: UpdateRelease) throws {
        let properties: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineDataURLKey as String: release.download,
            kLSQuarantineOriginURLKey as String: release.page,
        ]
        try (file as NSURL).setResourceValue(properties, forKey: .quarantinePropertiesKey)
    }

    func publish() throws {
        defer { discard() }
        guard getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0,
              renamex_np(file.path, destination.path, UInt32(RENAME_EXCL)) == 0
        else { throw UpdateFailure.save }
    }

    func discard() {
        unlink(file.path)
        rmdir(file.deletingLastPathComponent().path)
    }
}
