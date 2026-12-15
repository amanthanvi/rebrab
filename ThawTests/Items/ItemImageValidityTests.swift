//
//  ItemImageValidityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Rebrab says whether its saved item pictures can be shown, and the keys it and the Widgets module share")
struct ItemImageValidityTests {
    @Test("The pictures are valid only while Screen Recording is on and app icons are off", arguments: [
        (true, false, true), (false, false, false), (true, true, false), (false, true, false),
    ])
    func verdict(screenRecording: Bool, usesAppIcons: Bool, valid: Bool) {
        #expect(ItemImageValidity.isValid(screenRecording: screenRecording, usesAppIcons: usesAppIcons) == valid)
    }

    @Test("Rebrab's own cache is deleted only when Screen Recording is missing, never because app icons are on")
    func apply() throws {
        let suite = "ItemImageValidityTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var removed = 0
        // Screen Recording on, app icons off: valid, files kept.
        ItemImageValidity.apply(screenRecording: true, usesAppIcons: false, store: defaults) { removed += 1 }
        #expect(defaults.bool(forKey: ItemImageValidity.key))
        #expect(removed == 0)
        // App icons on, Screen Recording still granted: not valid for the module, but the cache stays, since Rebrab still captures.
        ItemImageValidity.apply(screenRecording: true, usesAppIcons: true, store: defaults) { removed += 1 }
        #expect(defaults.object(forKey: ItemImageValidity.key) as? Bool == false)
        #expect(removed == 0)
        // Screen Recording revoked: not valid, and the files go.
        ItemImageValidity.apply(screenRecording: false, usesAppIcons: false, store: defaults) { removed += 1 }
        #expect(defaults.object(forKey: ItemImageValidity.key) as? Bool == false)
        #expect(removed == 1)
    }

    /// A disk store over a temporary folder, with a cache file in it, so deletion is the real one.
    private func temporaryStore() throws -> (store: MenuBarItemImageCacheDiskStore, file: URL, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ItemImageValidity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = MenuBarItemImageCacheDiskStore(cachesDirectory: folder)
        let file = try #require(store.cacheFileURL)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("pictures".utf8).write(to: file)
        return (store, file, folder)
    }

    @Test("The watcher applies the first state, skips an equal first value, and applies a different one at once, through a real disk store")
    func watcher() async throws {
        let suite = "ItemImageValidityTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (diskStore, file, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        typealias Inputs = ItemImageValidity.Inputs
        let granted = Inputs(screenRecording: true, usesAppIcons: false)
        let iconsOn = Inputs(screenRecording: true, usesAppIcons: true)
        let revoked = Inputs(screenRecording: false, usesAppIcons: false)
        // The observation's first value equals the state applied: nothing more is done, and the cache stays.
        let (equalFirst, equalContinuation) = AsyncStream<Inputs>.makeStream()
        let first = ItemImageValidity.watch(initial: granted, changes: equalFirst, store: defaults) { diskStore.removeCacheFiles() }
        equalContinuation.yield(granted)
        equalContinuation.finish()
        await first.value
        #expect(defaults.bool(forKey: ItemImageValidity.key))
        _ = await diskStore.readSaveFileAfterQueuedWork()
        #expect(FileManager.default.fileExists(atPath: file.path))
        // App icons on, Screen Recording still granted: not valid, and Rebrab's own cache stays.
        let (icons, iconsContinuation) = AsyncStream<Inputs>.makeStream()
        let second = ItemImageValidity.watch(initial: granted, changes: icons, store: defaults) { diskStore.removeCacheFiles() }
        iconsContinuation.yield(iconsOn)
        iconsContinuation.finish()
        await second.value
        #expect(defaults.object(forKey: ItemImageValidity.key) as? Bool == false)
        _ = await diskStore.readSaveFileAfterQueuedWork()
        #expect(FileManager.default.fileExists(atPath: file.path), "app icons on never deletes the cache")
        // A first value that differs is a change made between the two reads: applied, not skipped, and the files go.
        let (differing, differingContinuation) = AsyncStream<Inputs>.makeStream()
        let third = ItemImageValidity.watch(initial: granted, changes: differing, store: defaults) { diskStore.removeCacheFiles() }
        differingContinuation.yield(revoked)
        differingContinuation.finish()
        await third.value
        #expect(defaults.object(forKey: ItemImageValidity.key) as? Bool == false)
        _ = await diskStore.readSaveFileAfterQueuedWork()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Screen Recording revoked at launch queues the deletion before the first read of the cache")
    func deletionBeforeTheFirstRead() async throws {
        let suite = "ItemImageValidityTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (diskStore, file, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        ItemImageValidity.apply(screenRecording: false, usesAppIcons: false, store: defaults) { diskStore.removeCacheFiles() }
        // The load that follows reads after the queued work, so it finds the files gone, not the stale ones.
        #expect(await diskStore.readSaveFileAfterQueuedWork() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// The Widgets module reads these by their text, from another process, so a rename here would silently
    /// blank or leak pictures and switches. Each is pinned in WidgetsCore's tests too.
    @Test("The keys and the cache format the Widgets module reads are the ones Rebrab writes")
    func sharedKeysArePinned() {
        #expect(ItemImageValidity.key == "RebrabItemImagesValid")
        #expect(Defaults.Key.alwaysUseAppIconForMenuBarItems.rawValue == "AlwaysUseAppIconForMenuBarItems")
        #expect(MenuBarItemImageCacheDiskStore.cacheVersion == 12)
        #expect(WidgetsSettings.networkAccessKey == "WidgetsNetworkAccess")
    }
}
