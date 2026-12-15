//
//  ItemImageValidity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Says whether the pictures in Rebrab's image cache file can be shown by anything outside Rebrab, such as a
/// widget's "another item's image" step in the Widgets module.
///
/// The file outlives the permission that made its pictures, and it is saved only when a capture changes
/// something, so its age says nothing. Rebrab is the one that knows. It writes `key` as true while Screen
/// Recording is on and app icons are off, and as false otherwise, and the module reads that key and shows the
/// last saved picture however old. It deletes the file only when Screen Recording is missing or revoked, because
/// the file is Rebrab's own cache: with app icons on, Rebrab still captures for Search, the hotkey list, Control
/// Center modules, items without a usable icon and alert reveals. The module doesn't need the deletion then, since
/// the key is already false.
@MainActor
enum ItemImageValidity {
    /// The key in Rebrab's defaults. Pinned to `HostItemImageCache.validKey` in ThawWidgets by a test.
    nonisolated static let key = "RebrabItemImagesValid"

    nonisolated static func isValid(screenRecording: Bool, usesAppIcons: Bool) -> Bool {
        screenRecording && !usesAppIcons
    }

    /// Whether the cache files go: only when Screen Recording is missing or revoked.
    nonisolated static func removesFiles(screenRecording: Bool) -> Bool {
        !screenRecording
    }

    /// Writes the verdict, and deletes the cache files when Screen Recording is missing or revoked.
    static func apply(screenRecording: Bool, usesAppIcons: Bool, store: UserDefaults = Defaults.store, removeFiles: () -> Void) {
        store.set(isValid(screenRecording: screenRecording, usesAppIcons: usesAppIcons), forKey: key)
        if removesFiles(screenRecording: screenRecording) { removeFiles() }
    }

    private static var watcher: Task<Void, Never>?

    /// The two things the verdict follows.
    struct Inputs: Equatable, Sendable {
        var screenRecording: Bool
        var usesAppIcons: Bool
    }

    /// Applies the verdict now, before anything reads the cache file, and again whenever Screen Recording or the
    /// app icons setting changes. The first state is applied here and not in the task, so a deletion is queued on
    /// the disk store before the load that follows can read a stale file.
    static func watch(permissions: AppPermissions, layout: LayoutSettings, diskStore: MenuBarItemImageCacheDiskStore) {
        let initial = Inputs(
            screenRecording: permissions.screenRecording.hasPermission, usesAppIcons: layout.alwaysUseAppIconForMenuBarItems
        )
        let changes = Observations {
            Inputs(screenRecording: permissions.screenRecording.hasPermission, usesAppIcons: layout.alwaysUseAppIconForMenuBarItems)
        }
        watcher?.cancel()
        watcher = watch(initial: initial, changes: changes) { diskStore.removeCacheFiles() }
    }

    /// The same, over any sequence of states and any deletion, so a test can drive it. The observation's first value is
    /// skipped only when it is the state already applied: one that differs (a change between the two reads) is applied.
    /// Returns the task, which ends with the sequence. It keeps nothing static, so a test can run it beside the app's own.
    @discardableResult
    static func watch(
        initial: Inputs,
        changes: some AsyncSequence<Inputs, Never> & Sendable,
        store: UserDefaults = Defaults.store,
        removeFiles: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        apply(screenRecording: initial.screenRecording, usesAppIcons: initial.usesAppIcons, store: store) { removeFiles() }
        return Task { @MainActor in
            var applied = initial
            for await state in changes where state != applied {
                applied = state
                apply(screenRecording: state.screenRecording, usesAppIcons: state.usesAppIcons, store: store) { removeFiles() }
            }
        }
    }
}
