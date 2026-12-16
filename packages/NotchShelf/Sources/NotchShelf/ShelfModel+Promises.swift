//
//  ShelfModel+Promises.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// Incoming promises join the shelf after delivery. Outgoing promises reserve the copy
/// until their write completes, even if the shelf has since stopped.
extension ShelfModel {
    /// Receives promised files from an app that offers only promises, each receiver into a new
    /// folder of the shelf's own. Each file joins the shelf once written.
    @discardableResult
    public func receive(_ receivers: [NSFilePromiseReceiver]) -> Bool {
        guard !isStopped else { return false }
        var started = false
        for receiver in receivers {
            let transfer: ShelfTransfer
            do {
                transfer = try storage.beginReceivingPromise()
            } catch {
                logFileError("couldn't make the shelf folder", error)
                return started
            }
            let destination = transfer.folder
            started = true
            receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: Self.promiseQueue) { @Sendable [weak self, transfer] file, error in
                let entry = error == nil ? transfer.deliveredEntry(file) : nil
                let contentHash = entry?.contentHash()
                Task { @MainActor [weak self, transfer] in
                    // The reader and every queued delivery keep the destination reserved.
                    withExtendedLifetime(transfer) {
                        Self.finishPromise(entry, contentHash: contentHash, model: self)
                        if let error { self?.logFileError("a promised file didn't arrive", error) }
                    }
                }
            }
        }
        return started
    }

    /// A successful delivery is still inside its original destination. On stop, only that
    /// verified entry is discarded. Empty folders are reclaimed when the reader is released.
    static func finishPromise(_ entry: ShelfEntry?, contentHash: String? = nil, model: ShelfModel?) {
        guard let entry, entry.stillExists else { return }
        guard let model, !model.isStopped else {
            ShelfTransfer.delete(entry)
            return
        }
        _ = model.addReceivedPromise(entry, contentHash: contentHash)
    }

    /// File errors may include private names or custom supplier text. Only known system domains
    /// and their numeric codes can go in the public diagnostic log.
    func logFileError(_ message: String, _ error: any Error) {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain:
            log(.warning, "\(message) (\(error.domain) \(error.code))")
        default:
            log(.warning, message)
        }
    }

    /// A drop of a file from disk out of the shelf succeeded: the item leaves. Its original was
    /// only copied.
    public func removeAfterDragOut(_ id: UUID) {
        guard let item = currentItem(id), !item.isOwnedCopy else { return }
        remove(id)
    }

    /// The provider owns its delegate and reservation until AppKit requests the copy or lets go.
    func copyProvider(for id: UUID) -> NSFilePromiseProvider? {
        guard let item = currentItem(id),
              let transfer = storage.protectCopy(item), let source = transfer.source else { return nil }
        let promise = ShelfCopyPromise(source: source, name: item.name, reservation: transfer) { [weak self] succeeded in
            guard succeeded, let self, !isStopped else { return }
            remove(id)
        }
        return promise.provider()
    }

    /// Promised files are written off the main thread, one at a time.
    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
}
