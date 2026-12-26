//
//  ClipboardIO.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchCoreUI
import Synchronization

typealias ClipContents = [[String: Data]]

struct PriorClipboard: Sendable {
    let count: Int
    let contents: ClipContents

    static func snapshot(_ board: some ClipReading, permit: ClipboardGate.Permit) throws -> Self {
        try permit.check()
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        guard board.allowed else { throw ClipboardFailure.unsafePaste }
        // An empty array means there is nothing to restore. AppKit returns
        // nil when it failed to enumerate the items, so a write is unsafe.
        let count = board.count
        guard count >= 0, let names = board.types, names.isEmpty || ClipboardFilter.allowed(types: names),
              ClipboardFilter.allowed(board.foreground, exclusions: []) else { throw ClipboardFailure.unsafePaste }
        var remaining = 16 * 1024 * 1024
        var contents = ClipContents()
        for (index, types) in names.enumerated() {
            var entry = [String: Data]()
            for type in types {
                try permit.check()
                guard deadline > .now, board.allowed, board.count == count, let data = board.data(type, index: index),
                      data.count <= remaining else { throw ClipboardFailure.unsafePaste }
                remaining -= data.count
                entry[type] = data
            }
            contents.append(entry)
        }
        guard count == board.count, names == board.types, board.allowed else { throw ClipboardFailure.unsafePaste }
        return Self(count: count, contents: contents)
    }
}

extension Clip {
    func export() throws -> ClipContents {
        switch self {
        case let .text(text):
            return [[ClipboardFilter.text: Data(text.utf8)]]
        case let .rich(text, rtf):
            return [[ClipboardFilter.text: Data(text.utf8), ClipboardFilter.rich: rtf]]
        case let .image(bytes):
            guard let image = ClipboardImage.preview(bytes, edge: 4096),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else {
                throw ClipboardFailure.invalid
            }
            return [["public.png": png]]
        case let .files(bookmarks):
            return try bookmarks.map { bookmark in
                guard let url = Self.resolve(bookmark) else { throw ClipboardFailure.stale }
                return [ClipboardFilter.file: url.dataRepresentation]
            }
        }
    }
}

/// NSPasteboard can block on another application's promised data. Keep only
/// one outstanding read, even when an unresponsive owner outlives the timeout.
final class ClipboardWorker: Sendable {
    private let queue = DispatchQueue(label: "Clipboard.reader", qos: .userInitiated)
    private let busy = Mutex(false)

    func run<T: Sendable>(
        timeout: TimeInterval = 1,
        _ read: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let admitted = busy.withLock { taken in
            guard !taken else { return false }
            taken = true
            return true
        }
        guard admitted else { throw ClipboardFailure.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            let reply = Mutex<CheckedContinuation<T, Error>?>(continuation)
            let deadline = DispatchTime.now() + timeout
            queue.async { [self] in
                let result = Result { try autoreleasepool(invoking: read) }
                busy.withLock { $0 = false }
                reply.withLock { pending in
                    guard let receiver = pending.take() else { return }
                    if DispatchTime.now() <= deadline {
                        receiver.resume(with: result)
                    } else {
                        receiver.resume(throwing: ClipboardFailure.unavailable)
                    }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: deadline) {
                reply.withLock { $0.take()?.resume(throwing: ClipboardFailure.unavailable) }
            }
        }
    }
}

/// A paste goes only to the exact live process that held focus. macOS may
/// deny activation or change focus during the wait.
typealias PasteTarget = NotchPasteTarget

extension NotchPasteTarget {
    @MainActor
    func activate() async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), Self(application: app) == self else { return false }
        if !app.isActive, !app.activate() { return false }
        for _ in 0 ..< 20 {
            if focused { return true }
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
        }
        return false
    }

    var focused: Bool {
        Self(application: NSWorkspace.shared.frontmostApplication) == self
    }

    @MainActor
    func send(key: CGKeyCode) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false),
              focused, PasteShortcut.canPost(), PasteShortcut.current() == key else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}

/// A failed write can still have cleared the previous contents. Its returned
/// count is the only revision we may repair.
enum ClipboardWrite {
    case written(Int)
    case cleared(Int)
    case superseded
    case refused

    var writtenCount: Int? {
        if case let .written(count) = self { return count }
        return nil
    }
}

/// Effects are injected as a group. No production closure reads the board
/// until a protected action or an authorized poll invokes it.
struct ClipboardIO {
    var read: @Sendable (ClipboardRequest) async throws -> ClipObservation
    var prompt: @Sendable (ClipboardGate.Permit) async throws -> Void
    var snapshot: @Sendable (ClipboardGate.Permit) async throws -> PriorClipboard
    var write: @MainActor (ClipContents, Int?) -> ClipboardWrite
    var activate: @MainActor (PasteTarget) async -> Bool
    var focused: @MainActor (PasteTarget) -> Bool
    var canPost: @MainActor () -> Bool
    var pasteKey: @MainActor () -> CGKeyCode?
    var send: @MainActor (PasteTarget, CGKeyCode) -> Bool
    var wait: @MainActor () async -> Void
    /// Reads the text in a stored picture. It blocks its caller until Vision is done.
    var recognize: @Sendable (Data, ClipboardGate.Permit) throws -> String = { try ClipboardImage.recognize($0, permit: $1) }

    static func system() -> Self {
        let worker = ClipboardWorker()
        return Self(
            read: { request in try await worker.run { try request.read(GeneralClipReader()) } },
            prompt: { permit in
                try await worker.run {
                    try permit.check()
                    let board = NSPasteboard.general
                    guard board.accessBehavior == .default || board.accessBehavior == .ask else { return }
                    _ = board.data(forType: .string)
                }
            },
            snapshot: { permit in try await worker.run { try PriorClipboard.snapshot(GeneralClipReader(), permit: permit) } },
            write: { contents, expected in
                let board = NSPasteboard.general
                guard expected == nil || board.accessBehavior == .alwaysAllow else { return .refused }
                return writeContents(contents, replacing: expected, to: board)
            },
            activate: { await $0.activate() },
            focused: { $0.focused },
            canPost: PasteShortcut.canPost,
            pasteKey: PasteShortcut.current,
            send: { $0.send(key: $1) },
            wait: { try? await Task.sleep(for: .milliseconds(550)) }
        )
    }

    @MainActor
    static func writeContents(_ contents: ClipContents, replacing expected: Int?, to board: NSPasteboard) -> ClipboardWrite {
        var items = [NSPasteboardItem]()
        for entry in contents {
            let item = NSPasteboardItem()
            for (type, data) in entry {
                guard item.setData(data, forType: .init(type)) else { return .refused }
            }
            items.append(item)
        }
        guard !items.isEmpty || expected != nil else { return .refused }
        if let expected, board.changeCount != expected { return .superseded }
        let owned = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == owned else { return .superseded }
        let written = items.isEmpty || board.writeObjects(items)
        guard board.changeCount == owned else { return .superseded }
        return written ? .written(owned) : .cleared(owned)
    }
}
