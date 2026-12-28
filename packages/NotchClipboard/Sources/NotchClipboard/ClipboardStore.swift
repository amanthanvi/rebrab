//
//  ClipboardStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

/// All access, including inactive Settings and lazy drag reads, shares this
/// queue. A connection and its decryption key live for a single operation.
struct ClipboardStore: Sendable {
    private static let queue = DispatchQueue(label: "Clipboard.storage", qos: .userInitiated)
    let path: URL
    let keys: any ClipboardKeyProviding
    private var history: URL { path.appending(path: "history.sqlite") }
    private var preferences: URL { path.appending(path: "settings.bin") }
    private var marker: URL { path.appending(path: "clear.pending") }
    private var pendingSettings: URL { path.appending(path: "settings.pending") }
    private var interrupted: Bool { FileManager.default.fileExists(atPath: marker.path) }

    static func local() -> Self {
        let identity = Bundle.main.bundleIdentifier ?? "unidentified"
        let path = URL.applicationSupportDirectory.appending(path: "Rebrab/Clipboard").appending(component: identity)
        return Self(path: path, keys: ClipboardKeychain(service: identity + ".clipboard"))
    }

    func loadSettings(permit: ClipboardGate.Permit) throws -> ClipboardSettings {
        try Self.queue.sync {
            try permit.check()
            if interrupted { try finishClear(permit: permit) }
            do {
                let metadata = try preferences.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard metadata.isRegularFile == true, metadata.isSymbolicLink != true, let size = metadata.fileSize, size <= 70 * 1024 else {
                    throw ClipboardFailure.invalid
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                guard !FileManager.default.fileExists(atPath: history.path) else { throw ClipboardFailure.invalid }
                return ClipboardSettings()
            }
            let cipher = try ClipboardCipher(key: keys.key(.settings, create: false))
            var settings = try ClipboardSettings.decode(cipher.open(Data(contentsOf: preferences), label: "settings"))
            // A verified privacy-off decision is itself a purge instruction.
            // Recover even if the process exited before writing clear.pending.
            if !settings.privacy, FileManager.default.fileExists(atPath: history.path) {
                try markAndClear(permit: permit)
            }
            if FileManager.default.fileExists(atPath: pendingSettings.path) {
                settings.recording = false
                settings.disclosure = 0
            }
            try permit.check()
            return settings
        }
    }

    func save(_ settings: ClipboardSettings, permit: ClipboardGate.Permit) throws {
        try Self.queue.sync {
            try permit.check()
            guard settings.valid, !interrupted else { throw ClipboardFailure.invalid }
            try prepareDirectory()
            // A failed or interrupted Stop must never revive an older opt-in.
            // The same rule protects an interruption while adding an exclusion.
            try permit.commit { try Data().write(to: pendingSettings, options: .atomic) }
            let cipher = try ClipboardCipher(key: keys.key(.settings, create: true))
            let data = try cipher.seal(JSONEncoder().encode(settings), label: "settings")
            try permit.commit {
                try data.write(to: preferences, options: .atomic)
                try FileManager.default.removeItem(at: pendingSettings)
            }
        }
    }

    /// The marker precedes key destruction. A failure leaves the namespace
    /// unusable until a fresh authorized attempt finishes the deletion.
    func clear(permit: ClipboardGate.Permit) throws {
        try Self.queue.sync { try markAndClear(permit: permit) }
    }

    private func markAndClear(permit: ClipboardGate.Permit) throws {
        try permit.check()
        try prepareDirectory()
        try permit.commit { try Data().write(to: marker, options: .atomic) }
        try finishClear(permit: permit)
    }

    private func finishClear(permit: ClipboardGate.Permit) throws {
        do {
            try permit.check()
            try keys.delete(.history)
            for suffix in ["", "-wal", "-shm", "-journal"] {
                let url = URL(fileURLWithPath: history.path + suffix)
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            }
            try FileManager.default.removeItem(at: marker)
        } catch {
            throw ClipboardFailure.failedClear
        }
    }

    private func prepareDirectory() throws {
        let manager = FileManager.default
        var directory = path
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw ClipboardFailure.invalid }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    private func transact<T>(permit: ClipboardGate.Permit, create: Bool = false, _ body: (ClipDatabase) throws -> T) throws -> T {
        try Self.queue.sync {
            try permit.check()
            guard !interrupted else { throw ClipboardFailure.failedClear }
            let exists = FileManager.default.fileExists(atPath: history.path)
            if !exists {
                guard create else { throw ClipboardFailure.stale }
                try prepareDirectory()
            }
            let key = try keys.key(.history, create: !exists)
            try permit.check()
            let result = try ClipDatabase(url: history, key: key).run(permit: permit, body)
            try permit.check()
            return result
        }
    }

    /// Returns the next expiry when recording alone can set it. A missing date calls for a full refresh.
    @discardableResult
    func record(_ clip: Clip, app: String?, now: Date, settings: ClipboardSettings, permit: ClipboardGate.Permit) throws -> Date? {
        guard clip.valid else { throw ClipboardFailure.invalid }
        let encoded = try PropertyListEncoder().encode(clip)
        return try transact(permit: permit, create: true) { db in
            var row = ClipRow(clip: clip, encoded: encoded, app: app, now: now, settings: settings)
            var rows = try db.load()
            if let duplicate = rows.firstIndex(where: { $0.digest == row.digest }) {
                row.pinned = rows[duplicate].pinned
                try db.remove(rows.remove(at: duplicate).id)
            }
            try db.insert(row, encoded: encoded)
            let retained = try prune(db, rows: rows + [row], now: now, settings: settings)
            // Only rows() reconciles an earlier retention policy, even for pinned copies.
            let lifetime = TimeInterval(settings.retentionHours) * 3600
            guard retained.allSatisfy({ $0.expires == $0.captured.addingTimeInterval(lifetime) }) else { return nil }
            return retained.lazy.filter { !$0.pinned }.map(\.expires).min()
        }
    }

    @discardableResult
    private func prune(_ db: ClipDatabase, rows: [ClipRow], now: Date, settings: ClipboardSettings) throws -> [ClipRow] {
        let retained = try ClipRow.retained(rows, now: now, settings: settings)
        let kept = Set(retained.map(\.id))
        for row in rows where !kept.contains(row.id) {
            try db.remove(row.id)
        }
        return retained
    }

    func rows(now: Date, settings: ClipboardSettings, permit: ClipboardGate.Permit) throws -> [ClipRow] {
        do {
            return try transact(permit: permit) { db in
                var rows = try db.load()
                for index in rows.indices where rows[index].pinned || rows[index].expires > now {
                    let expiry = rows[index].captured.addingTimeInterval(Double(settings.retentionHours) * 3600)
                    if rows[index].expires != expiry {
                        rows[index].expires = expiry
                        try db.updateExpiry(rows[index])
                    }
                }
                return try prune(db, rows: rows, now: now, settings: settings)
            }
        } catch ClipboardFailure.stale {
            return []
        }
    }

    func item(_ id: UUID, now: Date, permit: ClipboardGate.Permit) throws -> Clip {
        try transact(permit: permit) { db in
            let row = try current(id, db: db, now: now)
            let item = try PropertyListDecoder().decode(Clip.self, from: db.payload(row))
            guard item.valid, item.kind == row.kind else { throw ClipboardFailure.invalid }
            return item
        }
    }

    private func current(_ id: UUID, db: ClipDatabase, now: Date) throws -> ClipRow {
        guard let row = try db.find(id),
              row.pinned || row.expires > now else { throw ClipboardFailure.stale }
        return row
    }

    enum Edit {
        case delete
        case pin
        case recognize(String)
    }

    /// Returns the revision this edit wrote, or nil for deletion. A later copy
    /// with the same digest must never inherit an existing search selection.
    @discardableResult
    func edit(_ id: UUID, _ change: Edit, now: Date, settings: ClipboardSettings, permit: ClipboardGate.Permit) throws -> UUID? {
        try transact(permit: permit) { db in
            var row = try current(id, db: db, now: now)
            switch change {
            case .delete:
                try db.remove(id)
                return nil
            case .pin:
                row.pinned.toggle()
            case let .recognize(text):
                guard row.kind == .image, row.recognized == nil else { throw ClipboardFailure.stale }
                row.recognized = ClipRow.bounded(text)
            }
            let encoded = try db.payload(row)
            try db.remove(id)
            row.revision = UUID()
            try db.insert(row, encoded: encoded)
            try prune(db, rows: db.load(), now: now, settings: settings)
            return row.id
        }
    }
}
