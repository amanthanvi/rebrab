//
//  InactiveNotchShortcut.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import SwiftUI
import ThawUI

/// An inactive action still reserves its saved chord. Clearing it needs neither
/// a live hotkey registration nor starting a module with access to private data.
struct InactiveNotchShortcut: View {
    let suite: NotchSuiteController
    let item: NotchSettingsShortcut

    @State private var saved: SavedNotchShortcut?
    @State private var failed = false

    var body: some View {
        LabeledContent {
            if let saved {
                HStack {
                    Text(verbatim: saved.combination.displayValue(spaceName: String(localized: "Space")))
                        .foregroundStyle(.secondary)
                    Button("Clear") {
                        failed = !saved.clear(in: suite)
                        reload()
                    }
                    .accessibilityHint(Text(item.title))
                }
            } else {
                Text(item.requirement)
                    .foregroundStyle(.secondary)
            }
        } label: {
            Text(item.title)
            if failed {
                Text("Couldn’t clear this shortcut. Try again.")
                    .foregroundStyle(.secondary)
            } else if saved != nil {
                Text(item.requirement)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: Defaults.store)) { _ in
            reload()
        }
    }

    private func reload() {
        let current = SavedNotchShortcut(key: item.key)
        if saved != current { saved = current }
    }
}

struct SavedNotchShortcut: Equatable {
    let key: String
    let combination: KeyCombination
    private let encoded: Data

    init?(key: String, store: HotkeyBindingStore = .notch) {
        guard let encoded = store.rawBindings()[key],
              let combination = try? HotkeyBindingStore.combination(from: encoded) else { return nil }
        self.key = key
        self.combination = combination
        self.encoded = encoded
    }

    /// Don't erase a binding that was replaced or went live while the button was on screen.
    @MainActor
    func clear(in suite: NotchSuiteController, store: HotkeyBindingStore = .notch) -> Bool {
        guard suite.hotkey(forKey: key) == nil, store.rawBindings()[key] == encoded else { return false }
        do {
            try store.set(nil, for: key)
            return store.rawBindings()[key] == nil
        } catch {
            return false
        }
    }
}
