//
//  ShelfCopyPromise.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Synchronization
import UniformTypeIdentifiers

/// The delegate for one drag. The provider owns it until AppKit requests the write or releases
/// the provider. An in-flight request holds the copy through its main-actor completion.
final class ShelfCopyPromise: NSObject, NSFilePromiseProviderDelegate {
    private let source: ShelfEntry
    private let name: String
    private let reservation: Mutex<ShelfTransfer?>
    private let finished: @MainActor @Sendable (Bool) -> Void

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    init(source: ShelfEntry, name: String, reservation: ShelfTransfer, finished: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.source = source
        self.name = name
        self.reservation = Mutex(reservation)
        self.finished = finished
    }

    func provider() -> NSFilePromiseProvider {
        let type = UTType(filenameExtension: source.url.pathExtension) ?? .data
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        // AppKit's delegate property is weak. The provider's userInfo retains the request.
        provider.userInfo = self
        return provider
    }

    func filePromiseProvider(_: NSFilePromiseProvider, fileNameForType _: String) -> String {
        name
    }

    func filePromiseProvider(_: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let transfer = reservation.withLock({ value in
            defer { value = nil }
            return value
        }) else {
            completionHandler(CocoaError(.userCancelled))
            return
        }
        let result = source.stillExists ? Self.write(source.url, to: url) : CocoaError(.fileReadNoSuchFile)
        completionHandler(result)
        let finished = finished
        Task { @MainActor in
            finished(result == nil)
            transfer.release()
        }
    }

    func operationQueue(for _: NSFilePromiseProvider) -> OperationQueue {
        Self.queue
    }

    /// Copies the shelf's file to the destination; returns the error, or nil once it is written.
    static func write(_ source: URL, to destination: URL) -> (any Error)? {
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            return nil
        } catch {
            return error
        }
    }
}
