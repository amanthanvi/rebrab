//
//  ShelfModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// The Shelf module (S7): files dropped on the notch, kept close for a while (ADR 0016 §3).
///
/// A file from disk is kept as a bookmark, never copied, and a drag out offers `.copy` only, so
/// Rebrab never moves or deletes an original. A file an app offers only as a promise is written
/// into Rebrab's own shelf folder and deleted when it leaves the shelf. Up to six files, each kept
/// for the retention period, survive a relaunch in the module's defaults. AirDrop, the share picker
/// and Quick Look come from each file's menu. Nothing runs while the shelf is idle but one timer
/// for the next file to expire.
@MainActor
public final class ShelfModule: NotchModule {
    public static let moduleID: ModuleID = "shelf"
    /// Files dropped on the notch land on the shelf, and a drag that reaches it opens the tray here.
    public static var acceptsDrops: Bool { true }

    private let storage: ShelfStorage
    private let launchFiles: [URL]
    private var context: NotchModuleContext?
    private var fileDropTarget: ShelfDropHandler?

    /// What the shelf holds, nil while the module is off.
    public private(set) var model: ShelfModel?

    /// - Parameters:
    ///   - storage: Where promised files are written; tests pass a scratch folder.
    ///   - launchFiles: Files to put on the shelf as it starts, from a Debug launch option, to
    ///     check the shelf without a drag.
    public init(storage: ShelfStorage = ShelfStorage(), launchFiles: [URL] = []) {
        self.storage = storage
        self.launchFiles = launchFiles
    }

    public func start(context: NotchModuleContext) throws {
        self.context = context
        let model = ShelfModel(
            defaults: context.defaults,
            storage: storage,
            now: { context.now },
            log: { level, message in context.log(level, message) }
        )
        model.load()
        if !launchFiles.isEmpty {
            model.add(fileURLs: launchFiles)
        }
        self.model = model
        fileDropTarget = .shelf(model)
        context.log(.info, "started with \(model.items.count) file(s) on the shelf")
    }

    public func stop() {
        model?.stop()
        model = nil
        fileDropTarget = nil
        context = nil
    }

    public var trayPage: NotchTrayPage? {
        guard let model else { return nil }
        return NotchTrayPage(id: id, title: String(localized: "Files"), systemImage: "tray.full", fileDropTarget: fileDropTarget) {
            AnyView(ShelfTrayView(model: model).id(ObjectIdentifier(model)))
        }
    }

    /// "Open Files" (NS-SHELF-010): opens the tray on the Files page, or closes it, through the tray
    /// shortcut's own rules. It has no default key; the user sets one under Settings › Notch ›
    /// Shortcuts.
    public var hotkeyActions: [NotchHotkeyAction] {
        [
            NotchHotkeyAction(id: "openFiles", title: String(localized: "Open Files")) { [weak self] in
                self?.context?.toggleOwnPage()
            },
        ]
    }

    public func settingsView() -> AnyView? {
        guard let model else { return nil }
        return AnyView(ShelfSettingsView(model: model))
    }
}

/// The shelf's settings under its switch: retention (NS-SHELF-004), the AirDrop target
/// (NS-SHELF-006), and emptying the shelf.
struct ShelfSettingsView: View {
    @Bindable var model: ShelfModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Keep files for", selection: $model.retention) {
                Text("An hour").tag(ShelfRetention.hour)
                Text("A day").tag(ShelfRetention.day)
                Text("A week").tag(ShelfRetention.week)
                Text("30 days").tag(ShelfRetention.month)
            }
            Toggle("Show an AirDrop target in the tray", isOn: $model.showsAirDrop)
            HStack {
                Text("Files you drop stay where they are; the shelf keeps a link to each, and a drag out copies.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear the Shelf") { model.removeAll() }
                    .disabled(model.items.isEmpty)
            }
        }
        .disabled(model.isStopped)
    }
}
