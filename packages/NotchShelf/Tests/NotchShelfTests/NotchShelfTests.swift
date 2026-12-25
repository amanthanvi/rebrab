//
//  NotchShelfTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchCoreUI
import NotchModuleTestSupport
import Synchronization
import Testing
@testable import NotchShelf

/// A scratch folder for one test: the user's files live in `files`, the shelf's own in `shelf`.
final class Scratch {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfTests-\(UUID().uuidString)", isDirectory: true)
    var files: URL { root.appendingPathComponent("files", isDirectory: true) }
    var shelf: URL { root.appendingPathComponent("shelf", isDirectory: true) }

    init() throws {
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    }

    func file(_ name: String, _ text: String = "scratch") throws -> URL {
        let url = files.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}

/// A shelf started on scratch storage for one test; `finish()` stops it.
@MainActor
final class RunningShelf {
    let scratch: Scratch
    let recorder: ContextRecorder
    let storage: ShelfStorage
    let module: ShelfModule
    /// Kept here because a stopped module has let go of its model.
    let model: ShelfModel

    init() throws {
        scratch = try Scratch()
        recorder = try ContextRecorder(module: "shelf")
        storage = ShelfStorage(folder: scratch.shelf)
        module = ShelfModule(storage: storage)
        try module.start(context: recorder.context)
        model = try #require(module.model)
    }

    func finish() {
        module.stop()
        recorder.tearDown()
    }
}

@MainActor
@Suite("ShelfModule")
struct ShelfModuleTests {
    @Test func declaresItsIDAndPermissions() {
        let module = ShelfModule()
        #expect(module.id.rawValue == "shelf")
        #expect(module.permissions == [])
    }

    @Test func declaresItsStaticMetadata() {
        #expect(ShelfModule.acceptsDrops)
    }

    @Test func startPublishesNothingAndOffersItsPage() throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        #expect(module.trayPage == nil, "Nothing before start")
        try module.start(context: recorder.context)
        defer { module.stop() }
        #expect(recorder.published.isEmpty, "The shelf takes no ear")
        #expect(module.trayPage?.title == "Files")
        #expect(module.settingsView() != nil)
        module.stop()
        #expect(module.model == nil)
        #expect(module.trayPage == nil)
    }

    @Test("Open Files opens the tray on the shelf's own page, with no default key, and does nothing once stopped (NS-SHELF-010)")
    func openFilesShortcut() throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        #expect(module.hotkeyActions.map(\.id) == ["openFiles"], "The ID is stored with the user's key: never rename it")
        #expect(module.hotkeyActions.first?.title == "Open Files")
        try module.start(context: recorder.context)
        try #require(module.hotkeyActions.first).perform()
        #expect(recorder.ownPageToggles == 1)
        module.stop()
        try #require(module.hotkeyActions.first).perform()
        #expect(recorder.ownPageToggles == 1, "A stopped shelf asks for nothing")
    }

    @Test("Files dropped from disk are bookmarks: the shelf never copies, moves or deletes them")
    func dropsAreBookmarks() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let original = try shelf.scratch.file("report.txt")
        #expect(shelf.model.add(fileURLs: [original]) == 1)
        await shelf.model.addTask?.value
        let item = try #require(shelf.model.items.first)
        #expect(!item.isOwnedCopy)
        #expect(shelf.model.url(for: item)?.standardizedFileURL == original.standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: shelf.scratch.shelf.path), "Nothing is written into the shelf folder")
        // Option-click on the close mark: the item goes, the original stays.
        shelf.model.remove(item.id)
        #expect(shelf.model.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path))
        // A non-file URL is never taken.
        #expect(shelf.model.add(fileURLs: [URL(string: "https://example.com")!]) == 0)
        await shelf.model.addTask?.value
    }

    @Test("Six files at most: a seventh lets the oldest go")
    func sixFiles() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let urls = try (1 ... 7).map { try shelf.scratch.file("f\($0).txt") }
        for url in urls {
            shelf.model.add(fileURLs: [url])
            await shelf.model.addTask?.value
            shelf.recorder.now = shelf.recorder.now.addingTimeInterval(1)
        }
        #expect(shelf.model.items.map(\.name) == (2 ... 7).map { "f\($0).txt" })
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "The oldest left the shelf, not the disk")
    }

    @Test("Adding a file already on the shelf refreshes its tile: newest place, retention from now, no second tile (#88)")
    func addingAgainRefreshes() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let first = try shelf.scratch.file("a.txt")
        let second = try shelf.scratch.file("b.txt")
        shelf.model.add(fileURLs: [first])
        await shelf.model.addTask?.value
        let id = try #require(shelf.model.items.first?.id)
        shelf.recorder.now = shelf.recorder.now.addingTimeInterval(60)
        shelf.model.add(fileURLs: [second])
        await shelf.model.addTask?.value
        shelf.recorder.now = shelf.recorder.now.addingTimeInterval(60)
        #expect(shelf.model.add(fileURLs: [first]) == 1)
        await shelf.model.addTask?.value
        #expect(shelf.model.items.map(\.name) == ["b.txt", "a.txt"], "a.txt moved to the newest place")
        #expect(shelf.model.items.last?.id == id, "The same tile, not a new one")
        #expect(shelf.model.items.last?.addedAt == shelf.recorder.now, "Its retention starts again")
        // The same file through a link is the same file.
        let link = shelf.scratch.root.appendingPathComponent("link-to-b.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
        shelf.model.add(fileURLs: [link])
        await shelf.model.addTask?.value
        #expect(shelf.model.items.map(\.name) == ["a.txt", "b.txt"])
        #expect(FileManager.default.fileExists(atPath: first.path) && FileManager.default.fileExists(atPath: second.path))
    }

    @Test("A drop is taken at once and matched off the main actor; two quick adds of one file make one tile")
    func addMatchesOffTheMainActor() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let file = try shelf.scratch.file("quick.txt")
        #expect(shelf.model.add(fileURLs: [file]) == 1, "Taken at once, so the drop is accepted")
        #expect(shelf.model.items.isEmpty, "The tiles change only once the match, off the main actor, is done")
        #expect(shelf.model.add(fileURLs: [file, file]) == 2)
        await shelf.model.addTask?.value
        #expect(shelf.model.items.map(\.name) == ["quick.txt"], "The later adds see the first one's tile, and one drop's repeats match each other")
    }

    @Test("A promised copy with the contents of one already on the shelf refreshes it, and the new copy is deleted (#88)")
    func samePromiseRefreshes() throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        func promise(_ name: String, _ contents: String) throws -> (file: URL, folder: URL) {
            let folder = try shelf.storage.newPromiseFolder()
            let file = folder.appendingPathComponent(name)
            try Data(contents.utf8).write(to: file)
            return (file, folder)
        }
        let photo = try promise("IMG_1.heic", "same picture")
        shelf.model.addReceivedPromise(photo.file, contentHash: ShelfStorage.contentHash(of: photo.file))
        let id = try #require(shelf.model.items.first?.id)
        shelf.recorder.now = shelf.recorder.now.addingTimeInterval(60)
        let again = try promise("IMG_1 2.heic", "same picture")
        shelf.model.addReceivedPromise(again.file, contentHash: ShelfStorage.contentHash(of: again.file))
        #expect(shelf.model.items.map(\.id) == [id])
        #expect(shelf.model.items.first?.addedAt == shelf.recorder.now)
        #expect(FileManager.default.fileExists(atPath: photo.file.path), "The first copy stays")
        #expect(!FileManager.default.fileExists(atPath: again.folder.path), "The duplicate and its folder go")
        let other = try promise("IMG_2.heic", "another picture")
        shelf.model.addReceivedPromise(other.file, contentHash: ShelfStorage.contentHash(of: other.file))
        #expect(shelf.model.items.count == 2)
    }

    @Test func contentHashIsSHA256() throws {
        let scratch = try Scratch()
        let file = scratch.root.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: file)
        #expect(ShelfStorage.contentHash(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(ShelfStorage.contentHash(of: scratch.root.appendingPathComponent("missing")) == nil)
    }

    @Test("The shelf survives a relaunch; a file it can't find stays, drawn as missing, until it expires")
    func survivesRelaunch() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let first = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try first.start(context: recorder.context)
        let kept = try scratch.file("kept.txt")
        let vanishing = try scratch.file("vanishing.txt")
        first.model?.add(fileURLs: [kept, vanishing])
        await first.model?.addTask?.value
        first.model?.retention = .week
        first.stop()
        // Relaunch: the list comes back from the module's defaults.
        try FileManager.default.removeItem(at: vanishing)
        let second = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try second.start(context: recorder.context)
        await second.model?.loadTask?.value
        #expect(second.model?.items.map(\.name) == ["kept.txt", "vanishing.txt"], "Its volume may come back")
        #expect(second.model?.items.last.flatMap { second.model?.peekURL(for: $0) } == nil)
        #expect(second.model?.retention == .week)
        second.stop()
        // Eight days later the week has passed.
        recorder.now = recorder.now.addingTimeInterval(8 * 86400)
        let third = ShelfModule(storage: ShelfStorage(folder: scratch.shelf))
        try third.start(context: recorder.context)
        await third.model?.loadTask?.value
        #expect(third.model?.items.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: kept.path), "Expiry never touches an original")
        third.stop()
    }

    @Test("A promised file is the shelf's own copy, deleted when it leaves, and its folder with it")
    func promisedCopiesAreDeleted() throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        // As NSFilePromiseReceiver would: the app writes the file into a new shelf folder.
        let folder = try shelf.storage.newPromiseFolder()
        let written = folder.appendingPathComponent("photo.jpg")
        try Data("jpeg".utf8).write(to: written)
        shelf.model.addReceivedPromise(written)
        let item = try #require(shelf.model.items.first)
        #expect(item.isOwnedCopy)
        #expect(shelf.model.url(for: item)?.standardizedFileURL == written.standardizedFileURL)
        shelf.model.remove(item.id)
        #expect(!FileManager.default.fileExists(atPath: written.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path), "The drop's emptied folder goes too")
        // A file outside the shelf folder is never taken as the shelf's own.
        let outside = try shelf.scratch.file("outside.jpg")
        shelf.model.addReceivedPromise(outside)
        #expect(shelf.model.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test("A launch file from the Debug option joins the shelf as it starts")
    func launchFiles() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let file = try scratch.file("launch.txt")
        let module = ShelfModule(storage: ShelfStorage(folder: scratch.shelf), launchFiles: [file])
        try module.start(context: recorder.context)
        defer { module.stop() }
        await module.model?.addTask?.value
        #expect(module.model?.items.map(\.name) == ["launch.txt"])
    }

    @Test("Only a drop that succeeded takes a dragged file off the shelf; a cancelled drag keeps it")
    func dragOutRule() {
        #expect(ShelfTileView.leavesShelf(after: .copy))
        #expect(ShelfTileView.leavesShelf(after: [.copy, .generic]))
        #expect(!ShelfTileView.leavesShelf(after: []))
        #expect(!ShelfTileView.leavesShelf(after: .move), "Only a copy; the shelf never offers a move")
    }
}

@Suite("Shelf contents")
struct ShelfContentsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func item(_ name: String, at offset: TimeInterval, owned: Bool = false) -> ShelfItem {
        ShelfItem(name: name, addedAt: start.addingTimeInterval(offset), source: owned ? .stored("x/\(name)") : .bookmark(Data(), scoped: false))
    }

    @Test func expiryFollowsTheRetention() {
        var contents = ShelfContents(items: [item("old", at: 0), item("new", at: 3000)])
        #expect(contents.nextExpiry(retention: .hour) == start.addingTimeInterval(3600))
        let expired = contents.expire(at: start.addingTimeInterval(3600), retention: .hour)
        #expect(expired.map(\.name) == ["old"])
        #expect(contents.items.map(\.name) == ["new"])
        #expect(contents.expire(at: start.addingTimeInterval(3600), retention: .day).isEmpty)
        #expect(ShelfContents().nextExpiry(retention: .day) == nil)
    }

    @Test func storedFormRoundTripsAndToleratesGarbage() {
        let contents = ShelfContents(items: [item("a", at: 0), item("b", at: 1, owned: true)])
        #expect(ShelfContents.decoded(contents.encoded()) == contents)
        #expect(ShelfContents.decoded(Data("not json".utf8)).items.isEmpty)
        #expect(ShelfContents.decoded(nil).items.isEmpty)
        #expect(ShelfRetention.allCases.map(\.rawValue) == ["hour", "day", "week", "month"])
        #expect(ShelfRetention.default == .day)
    }

    @Test func storageDeletesOnlyItsOwnFiles() throws {
        let scratch = try Scratch()
        let storage = ShelfStorage(folder: scratch.shelf)
        let original = try scratch.file("mine.txt")
        storage.deleteOwned(ShelfItem(name: "mine.txt", addedAt: start, source: try storage.bookmark(for: original)))
        #expect(FileManager.default.fileExists(atPath: original.path), "A bookmark's original is never deleted")
        storage.deleteOwned(ShelfItem(name: "x", addedAt: start, source: .stored("../files/mine.txt")))
        #expect(FileManager.default.fileExists(atPath: original.path), "A stored path never climbs out of the shelf folder")
        #expect(storage.storedPath(of: original) == nil)
    }
}


@MainActor
@Suite("Shelf storage and promises")
struct ShelfStorageTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("Stored paths resolve only strictly inside the shelf folder; a name with two dots is fine")
    func containment() throws {
        let scratch = try Scratch()
        let storage = ShelfStorage(folder: scratch.shelf)
        let folder = try storage.newPromiseFolder()
        let dotted = folder.appendingPathComponent("draft..final.pdf")
        try Data("pdf".utf8).write(to: dotted)
        let path = try #require(storage.storedPath(of: dotted))
        #expect(storage.resolve(ShelfItem(name: "draft..final.pdf", addedAt: start, source: .stored(path)))?.url.lastPathComponent == "draft..final.pdf")
        for refused in ["", ".", "..", "../files/x", "/etc/hosts"] {
            #expect(storage.contained(refused) == nil, "\(refused) is refused")
            #expect(storage.resolve(ShelfItem(name: "x", addedAt: start, source: .stored(refused))) == nil)
        }
        // Deleting "." or "" never takes the shelf folder.
        storage.deleteOwned(ShelfItem(name: "x", addedAt: start, source: .stored(".")))
        storage.deleteOwned(ShelfItem(name: "x", addedAt: start, source: .stored("")))
        #expect(FileManager.default.fileExists(atPath: dotted.path))
    }

    @Test("A shelf folder reached through a link still works, and a link out of it is refused")
    func symlinks() throws {
        let scratch = try Scratch()
        let real = scratch.root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = scratch.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let storage = ShelfStorage(folder: link)
        let folder = try storage.newPromiseFolder()
        let file = folder.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: file)
        #expect(storage.storedPath(of: file) != nil)
        // A link inside the folder that points at the user's file is never the shelf's own.
        let original = try scratch.file("original.txt")
        try FileManager.default.createSymbolicLink(at: real.appendingPathComponent("escape.txt"), withDestinationURL: original)
        #expect(storage.contained("escape.txt") == nil)
        storage.deleteOwned(ShelfItem(name: "escape.txt", addedAt: start, source: .stored("escape.txt")))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test("A stored copy drags out as a promise: the shelf's copy goes only after the write finished")
    func copyDragOutWritesBeforeDeleting() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let folder = try shelf.storage.newPromiseFolder()
        let file = folder.appendingPathComponent("mail.pdf")
        try Data("pdf".utf8).write(to: file)
        shelf.model.addReceivedPromise(file)
        let item = try #require(shelf.model.items.first)
        // A bookmark's rule doesn't apply: a dropped stored copy waits for its write.
        shelf.model.removeAfterDragOut(item.id)
        #expect(shelf.model.items.count == 1)
        let provider = try #require(shelf.model.copyProvider(for: item.id))
        let promise = try #require(provider.delegate)
        let destination = shelf.scratch.files.appendingPathComponent("mail.pdf")
        let copyExistedWhenWritten = Mutex(false)
        promise.filePromiseProvider(provider, writePromiseTo: destination) { error in
            #expect(error == nil)
            copyExistedWhenWritten.withLock { $0 = FileManager.default.fileExists(atPath: file.path) }
        }
        #expect(copyExistedWhenWritten.withLock { $0 }, "The shelf's copy was still there for the write")
        #expect(FileManager.default.fileExists(atPath: destination.path))
        for _ in 0 ..< 50 where !shelf.model.items.isEmpty {
            await Task.yield()
        }
        #expect(shelf.model.items.isEmpty, "Written: the item leaves")
        #expect(!FileManager.default.fileExists(atPath: file.path), "and the shelf's copy goes, after the write")
    }

    @Test("A stored copy whose file is gone leaves the shelf at launch")
    func goneStoredCopyLeavesAtLaunch() async throws {
        let scratch = try Scratch()
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        let storage = ShelfStorage(folder: scratch.shelf)
        let first = ShelfModule(storage: storage)
        try first.start(context: recorder.context)
        let folder = try storage.newPromiseFolder()
        let file = folder.appendingPathComponent("gone.pdf")
        try Data("pdf".utf8).write(to: file)
        first.model?.addReceivedPromise(file)
        first.stop()
        try FileManager.default.removeItem(at: file)
        let second = ShelfModule(storage: storage)
        try second.start(context: recorder.context)
        defer { second.stop() }
        await second.model?.loadTask?.value
        #expect(second.model?.items.isEmpty == true)
    }

    @Test(
        "A stored copy that leaves the shelf while its drag out is written keeps its file for the write, which then deletes it",
        arguments: ["evicted", "expired", "removed", "cleared"], [true, false]
    )
    func copyLeavesDuringItsWrite(how: String, succeeded: Bool) async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        shelf.model.retention = .hour
        let folder = try shelf.storage.newPromiseFolder()
        let file = folder.appendingPathComponent("mail.pdf")
        try Data("pdf".utf8).write(to: file)
        shelf.model.addReceivedPromise(file)
        let item = try #require(shelf.model.items.first)
        let provider = try #require(shelf.model.copyProvider(for: item.id))
        switch how {
        case "evicted":
            for index in 1 ... 6 {
                shelf.recorder.now = shelf.recorder.now.addingTimeInterval(1)
                shelf.model.add(fileURLs: [try shelf.scratch.file("f\(index).txt")])
                await shelf.model.addTask?.value
            }
        case "expired":
            shelf.recorder.now = shelf.recorder.now.addingTimeInterval(2 * 3600)
            shelf.model.retention = .hour
        case "removed":
            shelf.model.remove(item.id)
        default:
            shelf.model.removeAll()
        }
        #expect(!shelf.model.items.contains { $0.id == item.id })
        #expect(FileManager.default.fileExists(atPath: file.path), "The write still reads it")
        let destination = shelf.scratch.root.appendingPathComponent(succeeded ? "mail.pdf" : "missing/mail.pdf")
        try startCopy(provider, to: destination) { error in
            #expect((error == nil) == succeeded)
        }
        await settleShelf { !FileManager.default.fileExists(atPath: file.path) }
        #expect(!FileManager.default.fileExists(atPath: file.path), "The write over, the copy goes")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("A failed promise write keeps the item and the shelf's copy")
    func failedCopyDragOutKeepsBoth() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let folder = try shelf.storage.newPromiseFolder()
        let file = folder.appendingPathComponent("photo.heic")
        try Data("heic".utf8).write(to: file)
        shelf.model.addReceivedPromise(file)
        let item = try #require(shelf.model.items.first)
        let provider = try #require(shelf.model.copyProvider(for: item.id))
        let promise = try #require(provider.delegate)
        let nowhere = shelf.scratch.root.appendingPathComponent("missing/dir/photo.heic")
        promise.filePromiseProvider(provider, writePromiseTo: nowhere) { error in
            #expect(error != nil)
        }
        await settleShelf { !ShelfTransfer.protectsFolder(folder.resolvingSymlinksInPath().standardizedFileURL) }
        #expect(shelf.model.items.map(\.id) == [item.id])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("A file from disk dragged out leaves the shelf after the drop; its original stays")
    func bookmarkDragOut() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        let original = try shelf.scratch.file("keep.txt")
        shelf.model.add(fileURLs: [original])
        await shelf.model.addTask?.value
        let item = try #require(shelf.model.items.first)
        shelf.model.removeAfterDragOut(item.id)
        #expect(shelf.model.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test("A sized tile's label fills it, so the drawn close mark sits on its hit box")
    func tileLabelFillsTheTile() async throws {
        let shelf = try RunningShelf()
        defer { shelf.finish() }
        shelf.model.add(fileURLs: [try shelf.scratch.file("tile.txt")])
        await shelf.model.addTask?.value
        let item = try #require(shelf.model.items.first)
        let tile = ShelfTileView(item: item, model: shelf.model, handler: ShelfDropHandler())
        #expect(tile.frame.size == ShelfTileView.size)
        tile.layoutSubtreeIfNeeded()
        #expect(tile.subviews.first?.frame == tile.bounds)
        tile.setFrameSize(CGSize(width: 90, height: 90))
        tile.layoutSubtreeIfNeeded()
        #expect(tile.subviews.first?.frame == tile.bounds)
        #expect(ShelfTileView.closeRect.maxX == ShelfTileView.size.width)
    }
}
