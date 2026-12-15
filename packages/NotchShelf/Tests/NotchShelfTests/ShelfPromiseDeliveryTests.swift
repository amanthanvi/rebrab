//
//  ShelfPromiseDeliveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchModuleTestSupport
import Synchronization
import Testing
@testable import NotchShelf

@MainActor
func settleShelf(_ ready: () -> Bool) async {
    for _ in 0 ..< 200 where !ready() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
func startCopy(_ provider: NSFilePromiseProvider, to destination: URL, then: @escaping @Sendable ((any Error)?) -> Void) throws {
    let delegate = try #require(provider.delegate)
    delegate.filePromiseProvider(provider, writePromiseTo: destination, completionHandler: then)
}

/// Drives the real AppKit entry point with the same callback queue contract as a promise supplier.
private final class ControlledPromiseReceiver: NSFilePromiseReceiver {
    private final class Delivery: @unchecked Sendable {
        let reader: (URL, (any Error)?) -> Void

        init(_ reader: @escaping (URL, (any Error)?) -> Void) {
            self.reader = reader
        }
    }

    private(set) var destination: URL?
    private var queue: OperationQueue?
    private var delivery: Delivery?

    override func receivePromisedFiles(
        atDestination destination: URL,
        options _: [AnyHashable: Any] = [:],
        operationQueue: OperationQueue,
        reader: @escaping (URL, (any Error)?) -> Void
    ) {
        self.destination = destination
        queue = operationQueue
        delivery = Delivery(reader)
    }

    @MainActor
    func deliver(_ url: URL, error: (any Error)? = nil, last: Bool = true) async throws {
        let delivery = try #require(delivery)
        let queue = try #require(queue)
        if last { self.delivery = nil }
        let offMain = await withCheckedContinuation { continuation in
            queue.addOperation {
                delivery.reader(url, error)
                continuation.resume(returning: !Thread.isMainThread)
            }
        }
        #expect(offMain, "The AppKit callback is invoked on its operation queue")
    }

    /// Releases the stand-in's final reader on AppKit's queue while the main actor is still busy.
    @MainActor
    func deliverBeforeMainActorResumes(_ url: URL) throws {
        let queue = try #require(queue)
        let callback = Mutex(delivery)
        delivery = nil
        let completed = DispatchSemaphore(value: 0)
        queue.addOperation {
            callback.withLock { reader in
                reader?.reader(url, nil)
                reader = nil
            }
            completed.signal()
        }
        try #require(completed.wait(timeout: .now() + .seconds(20)) == .success)
    }
}

@MainActor
@Suite("Shelf file-promise delivery")
struct ShelfPromiseDeliveryTests {
    @Test("The real receive call protects its destination and accepts a background delivery")
    func receiverRetainsDestination() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let folder = try #require(receiver.destination)
        #expect(storage.sweepOrphans(keeping: []) == 0)
        let file = folder.appendingPathComponent("sample.txt")
        try Data("contents".utf8).write(to: file)

        await model.loadTask?.value
        try await receiver.deliver(file)
        await settleShelf { model.items.count == 1 }
        #expect(model.items.first?.name == "sample.txt")
        #expect(model.items.first?.contentHash == ShelfStorage.contentHash(of: file))
        #expect(storage.sweepOrphans(keeping: model.items) == 0)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("The main-actor delivery keeps the reservation after the last reader is released")
    func queuedDeliveryKeepsReservationAfterReaderRelease() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let folder = try #require(receiver.destination)
        let file = folder.appendingPathComponent("queued.txt")
        try Data("queued".utf8).write(to: file)

        try receiver.deliverBeforeMainActorResumes(file)
        #expect(model.items.isEmpty)
        #expect(storage.sweepOrphans(keeping: []) == 0)
        #expect(FileManager.default.fileExists(atPath: file.path))
        await settleShelf { model.items.count == 1 }
        #expect(model.items.map(\.name) == ["queued.txt"])
    }

    @Test("Duplicate delivery of the same entry keeps the existing tile's own file")
    func duplicateDeliveryPreservesItsOwnFile() throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        let file = try storage.newPromiseFolder().appendingPathComponent("repeated.txt")
        let data = Data("same entry".utf8)
        try data.write(to: file)
        let digest = try #require(ShelfStorage.contentHash(of: file))
        #expect(model.addReceivedPromise(file, contentHash: digest))
        let id = try #require(model.items.first?.id)

        recorder.now = recorder.now.addingTimeInterval(60)
        #expect(model.addReceivedPromise(file, contentHash: digest))
        #expect(model.items.map(\.id) == [id])
        #expect(model.items.first?.addedAt == recorder.now)
        #expect((try? Data(contentsOf: file)) == data)
    }

    @Test("A failure logs only safe text and leaves the folder for sibling deliveries")
    func failureRedactsAndPreservesSiblingDestination() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let folder = try #require(receiver.destination)
        let userInfo = [NSLocalizedDescriptionKey: "Private attachment.pdf"]
        try await receiver.deliver(folder, error: NSError(domain: "Private supplier", code: 42, userInfo: userInfo), last: false)
        await settleShelf { recorder.logs.contains { $0.level == .warning } }
        #expect(recorder.logs.filter { $0.level == .warning }.map(\.message) == ["a promised file didn't arrive"])
        #expect(FileManager.default.fileExists(atPath: folder.path))

        let file = folder.appendingPathComponent("received.txt")
        try Data("valid".utf8).write(to: file)
        try await receiver.deliver(file)
        await settleShelf { !model.items.isEmpty }
        #expect(model.items.map(\.name) == ["received.txt"])
    }

    @Test("Failure to create the promise destination logs only safe text")
    func folderFailureIsRedacted() throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let root = try scratch.file("private-root.txt")
        let module = ShelfModule(storage: ShelfStorage(folder: root))
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let warnings = recorder.logs.filter { $0.level == .warning }.map(\.message)
        #expect(receiver.destination == nil)
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("couldn't make the shelf folder") == true)
        #expect(warnings.allSatisfy { !$0.contains("private-root.txt") })
    }

    @Test("An incoming symlink cannot adopt, deduplicate or delete an active outgoing copy", arguments: [true, false])
    func incomingLinkLeavesReservedSource(stopped: Bool) async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        let source = try storage.newPromiseFolder().appendingPathComponent("outgoing.txt")
        try Data("source".utf8).write(to: source)
        #expect(model.addReceivedPromise(source, contentHash: ShelfStorage.contentHash(of: source)))
        let item = try #require(model.items.first)
        let provider = try #require(model.copyProvider(for: item.id))

        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let folder = try #require(receiver.destination)
        let link = folder.appendingPathComponent("provider-link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        recorder.now = recorder.now.addingTimeInterval(60)
        if stopped { module.stop() }
        try await receiver.deliver(link)
        await settleShelf { !FileManager.default.fileExists(atPath: folder.path) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(model.items == [item], "The link did not update or replace the original tile")
        let destination = scratch.files.appendingPathComponent("outgoing.txt")
        try startCopy(provider, to: destination) { #expect($0 == nil) }
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("Late cleanup of an already adopted delivery never queues deletion of its outgoing source")
    func lateCleanupRefusesReservedSource() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        let model = try #require(module.model)
        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let folder = try #require(receiver.destination)
        let source = folder.appendingPathComponent("copy.txt")
        try Data("copy".utf8).write(to: source)
        try await receiver.deliver(source)
        await settleShelf { !model.items.isEmpty }
        let id = try #require(model.items.first?.id)
        let provider = try #require(model.copyProvider(for: id))
        let path = try #require(storage.storedPath(of: source))
        let entry = try #require(storage.ownedEntry(at: path))
        module.stop()
        ShelfModel.finishPromise(entry, model: model)
        #expect(FileManager.default.fileExists(atPath: source.path))
        // This duplicate callback is valid for the destination; the boundary still protects
        // the source until the provider writes, and leaves a saved tile's file in place.
        let destination = scratch.files.appendingPathComponent("copy.txt")
        try startCopy(provider, to: destination) { #expect($0 == nil) }
        await settleShelf { !ShelfTransfer.protectsFolder(folder) }
        #expect(!ShelfTransfer.protectsFolder(folder))
        #expect(FileManager.default.fileExists(atPath: destination.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test("A valid delivery after stop is removed from its own destination")
    func stoppedShelfDiscardsItsOwnDelivery() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try module.start(context: recorder.context)
        let model = try #require(module.model)
        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let folder = try #require(receiver.destination)
        let late = folder.appendingPathComponent("late.txt")
        try Data("late".utf8).write(to: late)
        module.stop()
        try await receiver.deliver(late)
        await settleShelf { !FileManager.default.fileExists(atPath: folder.path) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(model.items.isEmpty)
    }

    @Test("A callback can only adopt or discard an entry from its own receiver's destination", arguments: [true, false])
    func receiverRefusesAnotherDestination(stopped: Bool) async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        await model.loadTask?.value
        let receiver = ControlledPromiseReceiver()
        model.receive([receiver])
        let destination = try #require(receiver.destination)
        let foreign = try storage.newPromiseFolder().appendingPathComponent("not-this-promise.txt")
        try Data("unrelated".utf8).write(to: foreign)
        if stopped { module.stop() }
        try await receiver.deliver(foreign)
        await settleShelf { !FileManager.default.fileExists(atPath: destination.path) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        #expect(model.items.isEmpty)
    }

    @Test("An abandoned provider releases the reservation and never owns the model")
    func providerAbandonmentAllowsRetryAndModelDeallocation() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        defer { module.stop() }
        await module.model?.loadTask?.value
        let currentModel = { [weak model = module.model] in model }
        let folder = try storage.newPromiseFolder()
        let source = folder.appendingPathComponent("copy.txt")
        try Data("copy".utf8).write(to: source)
        #expect(currentModel()?.addReceivedPromise(source) == true)
        let id = try #require(currentModel()?.items.first?.id)
        var abandoned = currentModel()?.copyProvider(for: id)
        #expect(abandoned?.delegate != nil)
        #expect(ShelfTransfer.protectsFolder(folder.resolvingSymlinksInPath().standardizedFileURL))
        abandoned = nil
        #expect(!ShelfTransfer.protectsFolder(folder.resolvingSymlinksInPath().standardizedFileURL))
        let retry = try #require(currentModel()?.copyProvider(for: id))
        #expect(retry.delegate != nil)
        module.stop()
        #expect(currentModel() == nil)
        withExtendedLifetime(retry) {
            #expect(FileManager.default.fileExists(atPath: source.path))
        }
    }

    @Test("The last independent outgoing reservation deletes a removed copy")
    func lastOutgoingReservationDeletesRemovedCopy() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        await model.loadTask?.value
        let folder = try storage.newPromiseFolder()
        let source = folder.appendingPathComponent("outgoing.txt")
        try Data("file".utf8).write(to: source)
        #expect(model.addReceivedPromise(source))
        let id = try #require(model.items.first?.id)
        var abandoned = model.copyProvider(for: id)
        #expect(abandoned?.delegate != nil)
        let writing = try #require(model.copyProvider(for: id))
        model.remove(id)
        abandoned = nil
        #expect(FileManager.default.fileExists(atPath: source.path))
        let destination = scratch.files.appendingPathComponent("outgoing.txt")
        try startCopy(writing, to: destination) { error in
            #expect(error == nil)
            #expect(FileManager.default.fileExists(atPath: source.path))
        }
        #expect(FileManager.default.fileExists(atPath: destination.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
        await settleShelf { !FileManager.default.fileExists(atPath: source.path) }
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }
}
