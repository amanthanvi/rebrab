//
//  WidgetStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Where the widgets are saved.
protocol WidgetLibraryStoring: AnyObject {
    func load() -> WidgetLibrary
    func save(_ library: WidgetLibrary)
}

/// Keeps the library as one JSON value in the module's defaults.
final class DefaultsWidgetStore: WidgetLibraryStoring {
    static let key = "RebrabWidgets.library"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> WidgetLibrary {
        defaults.data(forKey: Self.key).map(WidgetLibrary.decode) ?? WidgetLibrary()
    }

    func save(_ library: WidgetLibrary) {
        // A library from a later format, or one that couldn't be read, is never written over.
        guard !library.isReadOnly, let data = try? library.encoded() else { return }
        defaults.set(data, forKey: Self.key)
    }
}
