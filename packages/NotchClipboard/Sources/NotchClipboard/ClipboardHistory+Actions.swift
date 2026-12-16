//
//  ClipboardHistory+Actions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A one-use receipt for the temporary write. No stored history entry or
/// authority to capture another item survives a reset.
struct PasteRestore {
    let operation: UUID
    let owned: Int
    let contents: ClipContents
}

/// Search is nonactivating. Its original frontmost process must stay in front
/// throughout preflight. Only the tray may ask an app to regain focus.
struct PasteDestination {
    let target: PasteTarget
    let dismissSearch: (@MainActor () -> Bool)?
}

extension ClipboardHistory {
    func search(owner: UUID, query: String, quickSearch: Bool = false) {
        guard available else { return }
        let permit = gate.issue()
        do {
            let rows = try store.rows(now: context.now, settings: settings, permit: permit)
            guard permit.current else { return }
            browser.show(owner: owner, rows: rows, query: query, quickSearch: quickSearch)
        } catch {
            browser.revoke()
            report(error)
        }
    }

    @discardableResult
    func edit(_ id: UUID, owner: UUID, change: ClipboardStore.Edit) -> Bool {
        guard available, !isPasting, browser.owns(id, owner: owner) else { return false }
        do {
            let replacement = try store.edit(id, change, now: context.now, settings: settings, permit: gate.issue())
            process(after: ClipBrowser.Edit(owner: owner, previous: id, replacement: replacement))
            return true
        } catch {
            report(error)
            return false
        }
    }

    func item(_ id: UUID, owner: UUID, permit: ClipboardGate.Permit) throws -> Clip {
        guard available, browser.owns(id, owner: owner) else { throw ClipboardFailure.revoked }
        return try store.item(id, now: context.now, permit: permit)
    }

    @discardableResult
    func copy(_ id: UUID, owner: UUID) -> Bool {
        guard !isPasting else { return false }
        let permit = gate.issue()
        do {
            let contents = try item(id, owner: owner, permit: permit).export()
            guard permit.current, browser.owns(id, owner: owner) else { return false }
            guard let count = io.write(contents, nil).writtenCount else { throw ClipboardFailure.unavailable }
            remember(count)
            restoreWarning = false
            error = nil
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Retiring capture authority cannot strand a temporary paste. Restoration
    /// reads no representations. The adapter rechecks macOS access and the
    /// exact count even after the host has retired the module context.
    func restorePaste(operation: UUID? = nil, allowed: Bool = true) {
        guard let restore = pendingRestore, operation == nil || operation == restore.operation else { return }
        pendingRestore = nil
        guard allowed, unlocked, session() else {
            restoreWarning = true
            return
        }
        switch io.write(restore.contents, restore.owned) {
        case let .written(count):
            remember(count)
            restoreWarning = false
        case .superseded:
            // A newer copy always wins.
            break
        case let .cleared(count):
            remember(count)
            restoreWarning = true
        case .refused:
            // If the original representations cannot be rebuilt, remove
            // only our own temporary copy when the OS still permits it.
            if unlocked, session(), let count = io.write([], restore.owned).writtenCount {
                remember(count)
            }
            restoreWarning = true
        }
    }

    @discardableResult
    func paste(_ id: UUID, owner: UUID, destination: PasteDestination? = nil) async -> Bool {
        guard !Task.isCancelled, !isPasting, available, browser.owns(id, owner: owner) else { return false }
        guard let destination = destination ?? target.map({ PasteDestination(target: $0, dismissSearch: nil) }),
              destination.dismissSearch == nil || io.focused(destination.target),
              context.permissionStatus(.accessibility) == .granted,
              io.canPost(), io.pasteKey() != nil, context.permissionStatus(.pasteboard) == .granted
        else {
            report(ClipboardFailure.unsafePaste)
            return false
        }
        let operation = UUID()
        activePaste = operation
        let permit = gate.issue()
        defer {
            restorePaste(operation: operation)
            if activePaste == operation { activePaste = nil }
        }
        do {
            try await beginPaste(id, owner: owner, destination: destination, operation: operation, permit: permit)
            await io.wait()
            if permit.current { error = nil }
            return true
        } catch {
            if permit.current, !Task.isCancelled { report(ClipboardFailure.unsafePaste) }
            return false
        }
    }

    private func beginPaste(_ id: UUID, owner: UUID, destination: PasteDestination, operation: UUID, permit: ClipboardGate.Permit) async throws {
        let target = destination.target
        let previous = try await io.snapshot(permit)
        guard permit.current, browser.owns(id, owner: owner), !Task.isCancelled else { throw ClipboardFailure.unsafePaste }
        if destination.dismissSearch == nil {
            guard await io.activate(target) else { throw ClipboardFailure.unsafePaste }
        }
        let contents = try item(id, owner: owner, permit: permit).export()
        // The target app may use a different keyboard layout.
        guard !Task.isCancelled, permit.current, browser.owns(id, owner: owner), io.focused(target),
              context.permissionStatus(.accessibility) == .granted,
              context.permissionStatus(.pasteboard) == .granted,
              io.canPost(), let key = io.pasteKey() else { throw ClipboardFailure.unsafePaste }
        if let dismiss = destination.dismissSearch {
            // Closing drops all decrypted results. No suspension or lookup by
            // selection is permitted between dismissal and this exact write.
            guard dismiss(), !Task.isCancelled, permit.current, browser.owner == nil, io.focused(target),
                  context.permissionStatus(.accessibility) == .granted,
                  context.permissionStatus(.pasteboard) == .granted, io.canPost() else { throw ClipboardFailure.unsafePaste }
        }
        try send(contents, replacing: previous, to: target, key: key, operation: operation, permit: permit)
    }

    private func send(_ contents: ClipContents, replacing previous: PriorClipboard, to target: PasteTarget, key: UInt16, operation: UUID, permit: ClipboardGate.Permit) throws {
        // Ask other clipboard managers to skip these temporary representations.
        let temporary = contents.map { item in
            var marked = item
            marked[ClipboardFilter.owned] = Data()
            marked["org.nspasteboard.TransientType"] = Data()
            return marked
        }
        let write = io.write(temporary, previous.count)
        switch write {
        case let .written(count), let .cleared(count):
            pendingRestore = PasteRestore(operation: operation, owned: count, contents: previous.contents)
            remember(count)
        case .refused, .superseded:
            throw ClipboardFailure.unsafePaste
        }
        guard write.writtenCount != nil, permit.current, io.focused(target), io.send(target, key) else {
            throw ClipboardFailure.unsafePaste
        }
    }
}
