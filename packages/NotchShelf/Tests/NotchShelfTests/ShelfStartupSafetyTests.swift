//
//  ShelfStartupSafetyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchModuleTestSupport
import Testing
@testable import NotchShelf

@MainActor
@Suite("Shelf startup safety")
struct ShelfStartupSafetyTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("Only stamped unreferenced promise folders are swept")
    func sweepPreservesUnfamiliarEntries() throws {
        let scratch = try Scratch()
        let storage = ShelfStorage(folder: scratch.shelf)
        let kept = try storage.newPromiseFolder()
        let file = kept.appendingPathComponent("keep.txt")
        try Data("kept".utf8).write(to: file)
        let item = ShelfItem(name: "keep.txt", addedAt: start, source: .stored(try #require(storage.storedPath(of: file))))
        let orphan = try storage.newPromiseFolder()
        try Data("orphan".utf8).write(to: orphan.appendingPathComponent("orphan.txt"))

        let former = try storage.newPromiseFolder()
        let renamed = scratch.shelf.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: former, to: renamed)
        let unfamiliar = scratch.shelf.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: unfamiliar, withIntermediateDirectories: false)
        let ordinary = scratch.shelf.appendingPathComponent("ordinary.txt")
        try Data("ordinary".utf8).write(to: ordinary)
        let outside = try scratch.file("outside.txt")
        let link = scratch.shelf.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(storage.sweepOrphans(keeping: [item]) == 1)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        for url in [file, renamed, unfamiliar, ordinary, link, outside] {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("A linked storage leaf is never swept, even if it leads to a stamped promise")
    func sweepRefusesLinkedLeaf() throws {
        let scratch = try Scratch()
        let storage = ShelfStorage(folder: scratch.shelf)
        let orphan = try storage.newPromiseFolder()
        let link = scratch.root.appendingPathComponent("linked-shelf", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: scratch.shelf)
        #expect(ShelfStorage(folder: link).sweepOrphans(keeping: []) == 0)
        #expect(FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test("An entry linked to a stamped folder is never swept through the link")
    func sweepRefusesLinkedPromise() throws {
        let scratch = try Scratch()
        let storage = ShelfStorage(folder: scratch.shelf)
        try FileManager.default.createDirectory(at: scratch.shelf, withIntermediateDirectories: false)
        let promise = try ShelfStorage(folder: scratch.files).newPromiseFolder()
        let file = promise.appendingPathComponent("linked.txt")
        try Data("keep".utf8).write(to: file)
        let link = scratch.shelf.appendingPathComponent(promise.lastPathComponent)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: promise)
        #expect(storage.sweepOrphans(keeping: []) == 0)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Public file warnings omit private error messages and unknown supplier domains")
    func fileWarningsAreRedacted() throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try module.start(context: recorder.context)
        defer { module.stop() }
        let model = try #require(module.model)
        let missing = scratch.files.appendingPathComponent("private-file.txt")
        #expect(model.add(fileURLs: [missing]) == 0)
        let userInfo = [NSLocalizedDescriptionKey: "private-file.txt from a file supplier"]
        model.logFileError("delivery failed", NSError(domain: NSCocoaErrorDomain, code: 42, userInfo: userInfo))
        model.logFileError("delivery failed", NSError(domain: "private-supplier", code: 42, userInfo: userInfo))
        let messages = recorder.logs.filter { $0.level == .warning }.map(\.message)
        #expect(messages.count == 3)
        #expect(messages.first?.hasPrefix("couldn't bookmark a dropped file (NSCocoaErrorDomain ") == true)
        #expect(messages.suffix(2) == ["delivery failed (NSCocoaErrorDomain 42)", "delivery failed"])
        #expect(messages.allSatisfy { !$0.contains("private-") })
    }

    @Test("Startup keeps an incoming promise until its last callback releases the folder")
    func incomingTransferSurvivesStartupSweep() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        var transfer: ShelfTransfer? = try storage.beginReceivingPromise()
        let folder = try #require(transfer?.folder)
        let file = folder.appendingPathComponent("incoming.txt")
        try Data("incoming".utf8).write(to: file)
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf.standardizedFileURL))
        try module.start(context: recorder.context)
        defer { module.stop() }
        await module.model?.loadTask?.value
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(module.model?.items.isEmpty == true)
        // The reader and queued deliveries have let go. With no saved tile this is an orphan.
        transfer = nil
        #expect(storage.sweepOrphans(keeping: []) == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("Startup expiry refuses saved symlink paths and still deletes a genuine legacy copy")
    func expiredSavedLinksLeaveOrdinaryFiles() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let folder = scratch.shelf.appendingPathComponent(UUID().uuidString)
        let linkedFolder = scratch.shelf.appendingPathComponent(UUID().uuidString)
        let ordinaryFolder = scratch.shelf.appendingPathComponent("ordinary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ordinaryFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: ordinaryFolder)
        let ordinary = scratch.shelf.appendingPathComponent("ordinary.txt")
        let other = ordinaryFolder.appendingPathComponent("other.txt")
        let link = folder.appendingPathComponent("link.txt")
        let legacy = folder.appendingPathComponent("legacy.txt")
        try Data("ordinary".utf8).write(to: ordinary)
        try Data("other".utf8).write(to: other)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: ordinary)
        try Data("legacy".utf8).write(to: legacy)
        let time = recorder.now.addingTimeInterval(-2 * 24 * 3600)
        let stored = [
            ShelfItem(name: "link", addedAt: time, source: .stored(folder.lastPathComponent + "/link.txt")),
            ShelfItem(name: "other", addedAt: time, source: .stored(linkedFolder.lastPathComponent + "/other.txt")),
            ShelfItem(name: "legacy", addedAt: time, source: .stored(folder.lastPathComponent + "/legacy.txt")),
        ]
        recorder.context.defaults.set(ShelfContents(items: stored).encoded(), forKey: ShelfModel.Key.contents)
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try module.start(context: recorder.context)
        defer { module.stop() }
        await module.model?.loadTask?.value
        #expect(module.model?.items.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: ordinary.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test("Startup expiry defers deleting an outgoing copy until its write completes", arguments: [true, false])
    func outgoingTransferSurvivesRestartExpiry(stamped: Bool) async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let first = ShelfModule(storage: storage)
        try first.start(context: recorder.context)
        let oldModel = try #require(first.model)
        let folder = stamped ? try storage.newPromiseFolder() : scratch.shelf.appendingPathComponent(UUID().uuidString)
        if !stamped { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let file = folder.appendingPathComponent("outgoing.txt")
        try Data("outgoing".utf8).write(to: file)
        #expect(oldModel.addReceivedPromise(file))
        let id = try #require(oldModel.items.first?.id)
        let provider = try #require(oldModel.copyProvider(for: id))
        first.stop()

        recorder.now = recorder.now.addingTimeInterval(2 * 24 * 3600)
        let second = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try second.start(context: recorder.context)
        defer { second.stop() }
        await second.model?.loadTask?.value
        #expect(second.model?.items.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: file.path))
        let destination = scratch.files.appendingPathComponent("outgoing.txt")
        try startCopy(provider, to: destination) { #expect($0 == nil) }
        await settleShelf { !ShelfTransfer.protectsFolder(folder.resolvingSymlinksInPath().standardizedFileURL) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("A new module leaves an evicted outgoing copy readable until its write finishes")
    func outgoingTransferSurvivesRestartSweep() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let first = ShelfModule(storage: storage)
        try first.start(context: recorder.context)
        let oldModel = try #require(first.model)
        let folder = try storage.newPromiseFolder()
        let file = folder.appendingPathComponent("outgoing.txt")
        let data = Data("outgoing".utf8)
        try data.write(to: file)
        #expect(oldModel.addReceivedPromise(file))
        let id = try #require(oldModel.items.first?.id)
        let provider = try #require(oldModel.copyProvider(for: id))
        oldModel.remove(id)
        first.stop()

        let second = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try second.start(context: recorder.context)
        defer { second.stop() }
        await second.model?.loadTask?.value
        #expect(second.model?.items.isEmpty == true)
        let destination = scratch.files.appendingPathComponent("outgoing.txt")
        try startCopy(provider, to: destination) { #expect($0 == nil) }
        #expect((try? Data(contentsOf: destination)) == data)
        await settleShelf { !ShelfTransfer.protectsFolder(folder.resolvingSymlinksInPath().standardizedFileURL) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
