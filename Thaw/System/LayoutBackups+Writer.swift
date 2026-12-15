//
//  LayoutBackups+Writer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarControlCore
import MenuBarModel

extension LayoutBackups {
    nonisolated enum ValidationFailure: Equatable, Sendable {
        case emptyLayout
        case invalidStructure
    }

    nonisolated enum SaveError: Error, Equatable, Sendable {
        case writeFailed(String)
        case directorySyncFailed(String)
        case readBackFailed
        /// Encoded, it's larger than a backup may be (maxFileSize).
        case tooLarge
    }

    nonisolated enum SaveResult: Equatable, Sendable {
        case saved(URL)
        case unchanged(URL)
        case invalid(ValidationFailure)
        case failed(SaveError)

        var recoverableURL: URL? {
            switch self {
            case let .saved(url), let .unchanged(url): url
            case .invalid, .failed: nil
            }
        }
    }

    nonisolated struct BackupLease: Hashable, Sendable {
        let id: UUID
        let url: URL
    }

    nonisolated struct BackupWriteOutcome: Equatable, Sendable {
        let result: SaveResult
        let lease: BackupLease?

        var recoverableURL: URL? { result.recoverableURL }
    }

    /// Used by fixtures and other synchronous callers. An atomic lease is available through BackupWriter.
    @discardableResult
    nonisolated static func save(_ backup: LayoutBackup, in folder: URL = directory(), sparing: [URL] = []) throws -> URL? {
        switch saveVerified(backup, in: folder, sparing: sparing) {
        case let .saved(url): url
        case .unchanged, .invalid: nil
        case let .failed(error): throw error
        }
    }

    private nonisolated static func saveVerified(_ backup: LayoutBackup, in folder: URL, sparing: [URL]) -> SaveResult {
        guard validate(backup) else {
            let empty = backup.itemSectionMap.isEmpty && backup.itemOrder.values.allSatisfy(\.isEmpty)
                && backup.pinnedHiddenBundleIDs.isEmpty && backup.pinnedAlwaysHiddenBundleIDs.isEmpty
            return .invalid(empty ? .emptyLayout : .invalidStructure)
        }
        let ring: Ring = backup.automatic == true ? .automatic : .user
        let newest = list(in: folder).first { Ring.of(fileName: $0.url.lastPathComponent) == ring }
        if let newest, newest.backup.sameLayout(as: backup), load(newest.url, in: folder) != nil {
            return .unchanged(newest.url)
        }
        let name = "\(ring.prefix)\(fileStamp(backup.created))-\(backup.reason.rawValue)-\(UUID().uuidString.prefix(8).lowercased()).json"
        let url = folder.appending(path: name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(backup)
            guard data.count <= maxFileSize else { return .failed(.tooLarge) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { return .failed(.writeFailed("Backup folder is not a directory")) }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try AtomicFile.write(data, to: url, permissions: 0o600)
        } catch {
            return .failed(.writeFailed(error.localizedDescription))
        }
        do {
            try syncBackupDirectory(folder)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return .failed(.directorySyncFailed(error.localizedDescription))
        }
        guard let checked = load(url, in: folder), checked.sameLayout(as: backup) else {
            try? FileManager.default.removeItem(at: url)
            return .failed(.readBackFailed)
        }
        prune(folder, ring: ring, keeping: keep, sparing: [url] + sparing)
        return .saved(url)
    }

    /// Sync the rename before admitting a mutation. This uses fsync for process-crash recovery.
    private nonisolated static func syncBackupDirectory(_ folder: URL) throws {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Serializes saves with lease acquisition and release, so pruning cannot overtake a newly saved or matched entry.
    actor BackupWriter {
        static let shared = BackupWriter()
        private static let diagLog = DiagLog(category: "LayoutBackups")
        private var sparedLeases: [UUID: URL] = [:]

        func acquireLease(for url: URL) -> BackupLease {
            let lease = BackupLease(id: UUID(), url: LayoutBackups.canonical(url))
            sparedLeases[lease.id] = lease.url
            return lease
        }

        func release(_ lease: BackupLease) {
            sparedLeases[lease.id] = nil
        }

        func isSpared(_ url: URL) -> Bool {
            sparedLeases.values.contains(LayoutBackups.canonical(url))
        }

        func save(
            _ backup: LayoutBackup, reason: LayoutBackup.Reason, in folder: URL, acquireLease: Bool = false
        ) -> BackupWriteOutcome {
            let result = LayoutBackups.saveVerified(backup, in: folder, sparing: Array(sparedLeases.values))
            if case let .failed(error) = result {
                Self.diagLog.error("Couldn't save a layout backup before \(reason.logToken): \(DiagnosticLogger.errorCode(error))")
            }
            let lease = acquireLease ? result.recoverableURL.map { self.acquireLease(for: $0) } : nil
            return BackupWriteOutcome(result: result, lease: lease)
        }

        /// Returns once previous queued writes have finished.
        func flush() {}
    }
}
