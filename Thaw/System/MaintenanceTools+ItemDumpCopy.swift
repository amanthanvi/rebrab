//
//  MaintenanceTools+ItemDumpCopy.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarModel

/// Copies an item dump the app wrote beside the logs, confined to that folder (wringer H-TRUST 03#2).
nonisolated extension MaintenanceTools {
    /// Validates a leaf item-dump filename written beside diagnostic logs.
    static func validatedItemDumpFileName(_ name: String) -> String? {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\0"),
              name.hasPrefix("item-dump-"),
              name.hasSuffix(".json"),
              name.count > "item-dump-.json".count
        else { return nil }
        return name
    }

    /// Opens a confined `item-dump-*.json` regular file inside `logDirectory` without following symlinks
    /// or hard links and writes its bytes atomically to `destination` directly from the verified descriptor.
    static func copyConfinedItemDump(
        named fileName: String,
        from logDirectory: URL = DiagnosticLogger.shared.logDirectory,
        to destination: URL
    ) throws {
        guard let validName = validatedItemDumpFileName(fileName) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let dirFD = DiagnosticLogger.openConfinedDirectory(at: logDirectory, createLeafIfMissing: false)
        guard dirFD >= 0 else {
            throw CocoaError(.fileReadNoPermission)
        }
        defer { close(dirFD) }

        let fd = openat(dirFD, validName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw CocoaError(errno == ENOENT ? .fileReadNoSuchFile : .fileReadNoPermission)
        }
        defer { close(fd) }

        guard DiagnosticLogger.validateOwnedSingleLinkRegularFile(fd) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }

        let data = try readAllBytes(from: fd, maxBytes: 64 * 1024 * 1024)
        try data.write(to: destination, options: .atomic)
    }

    private static func readAllBytes(from fd: Int32, maxBytes: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { ptr in
                read(fd, ptr.baseAddress, ptr.count)
            }
            if count > 0 {
                guard data.count + count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw CocoaError(.fileReadUnknown)
            }
        }
    }
}
