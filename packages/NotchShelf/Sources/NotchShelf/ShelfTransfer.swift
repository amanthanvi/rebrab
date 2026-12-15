//
//  ShelfTransfer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization

/// Reservations and deferred deletion outlive any one Shelf model. A reservation belongs to an
/// incoming reader or to the outgoing provider and its in-flight write.
final class ShelfTransfer: Sendable {
    private struct Reservation: Sendable {
        let directory: ShelfDirectory
        let source: ShelfEntry.Identity?
    }

    private struct State: Sendable {
        var active: [UUID: Reservation] = [:]
        var pending: [ShelfEntry.Identity: ShelfEntry] = [:]

        func protectsFolder(_ folder: URL) -> Bool {
            let path = folder.path
            return active.values.contains {
                let directory = $0.directory.url.path
                return directory == path || directory.hasPrefix(path + "/")
            }
        }

        mutating func delete(_ entry: ShelfEntry, deferringIfReserved: Bool) {
            if active.values.contains(where: { $0.source == entry.identity }) {
                if deferringIfReserved { pending[entry.identity] = entry }
                return
            }
            entry.remove()
            if !protectsFolder(entry.parent.url) { entry.parent.removeIfEmpty() }
        }
    }

    private static let state = Mutex(State())
    private let id: UUID
    let directory: ShelfDirectory
    let source: ShelfEntry?

    var folder: URL { directory.url }

    init(directory: ShelfDirectory, source: ShelfEntry? = nil) {
        let id = UUID()
        self.id = id
        self.directory = directory
        self.source = source
        let reservation = Reservation(directory: directory, source: source?.identity)
        Self.state.withLock { $0.active[id] = reservation }
    }

    deinit {
        release()
    }

    func release() {
        Self.state.withLock { state in
            guard let reservation = state.active.removeValue(forKey: id) else { return }
            if let source = reservation.source {
                if let deferred = state.pending.removeValue(forKey: source) { state.delete(deferred, deferringIfReserved: true) }
            } else if !state.protectsFolder(reservation.directory.url) {
                reservation.directory.removeIfEmpty()
            }
        }
    }

    /// Incoming cleanup cannot remove an outgoing source. An explicit removal of a saved
    /// tile records the delete until the last outgoing reservation ends.
    static func delete(_ entry: ShelfEntry, deferringIfReserved: Bool = false) {
        state.withLock { $0.delete(entry, deferringIfReserved: deferringIfReserved) }
    }

    static func protectsFolder(_ folder: URL) -> Bool {
        state.withLock { $0.protectsFolder(folder) }
    }

    /// AppKit reports a direct child of this receiver's destination. A link at that name can
    /// be unlinked, while its target remains outside the authority of this transfer.
    func deliveredEntry(_ file: URL) -> ShelfEntry? {
        guard file.isFileURL, file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == folder.path,
              let entry = ShelfEntry(file.lastPathComponent, in: directory) else { return nil }
        if entry.isLink { Self.delete(entry) }
        return entry.isCopy ? entry : nil
    }
}
