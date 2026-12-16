//
//  TriggerControlHost.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Observation
import ThawModuleKit

/// Lives across connection changes so a Search panel already open observes the first
/// authenticated catalog too. Each connection clears its own catalog before replacement.
@MainActor
@Observable
final class TriggerControlHost {
    private(set) var choices: [TriggerRunChoice] = []
    @ObservationIgnored private var sampling: Task<Void, Never>?
    @ObservationIgnored private var watchToken: UUID?
    @ObservationIgnored private var widthWatcher: ActiveMenuBarDisplayWatcher?
    @ObservationIgnored private let read: @MainActor ([String]) async -> [Data?]

    init(read: @escaping @MainActor ([String]) async -> [Data?] = TriggerIconReader.read) {
        self.read = read
    }

    func clear() {
        choices = []
        widthWatcher = nil
        watchToken = nil
        sampling?.cancel()
        sampling = nil
    }

    /// A second press of a stale row must not be sent even before the module updates its catalog.
    func consume(_ choice: TriggerRunChoice) -> Bool {
        guard let index = choices.firstIndex(of: choice) else { return false }
        choices.remove(at: index)
        return true
    }

    func update(
        _ state: TriggerControlState,
        isCurrent: @escaping @MainActor () -> Bool,
        send: @escaping @MainActor (TriggerControlCommand) -> Void
    ) {
        switch state {
        case let .choices(rows):
            choices = rows
        case let .moreChoices(after, rows):
            guard choices.last?.token == after, choices.count + rows.count <= TriggerControlState.maximumChoices,
                  Set(choices.map(\.id)).isDisjoint(with: rows.map(\.id)) else { return }
            choices += rows
        case let .watchWidth(token):
            widthWatcher = nil
            guard let token else { return }
            watchWidth(token, isCurrent: isCurrent, send: send)
        case let .watch(token, items):
            watchToken = token
            sampling?.cancel()
            sampling = nil
            guard !items.isEmpty else { return }
            sampling = Task { [weak self, read] in
                while !Task.isCancelled, self?.watchToken == token, isCurrent() {
                    let fingerprints = await read(items)
                    guard !Task.isCancelled, self?.watchToken == token, isCurrent() else { return }
                    send(.samples(token: token, fingerprints: fingerprints))
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
        }
    }

    /// A change in resolution can leave the active display ID unchanged. Read it
    /// again when screens change or wake as well as when the menu bar switches.
    private func watchWidth(
        _ token: UUID,
        isCurrent: @escaping @MainActor () -> Bool,
        send: @escaping @MainActor (TriggerControlCommand) -> Void
    ) {
        let watcher = ActiveMenuBarDisplayWatcher()
        widthWatcher = watcher
        let read: @MainActor () -> Void = { [weak self, weak watcher] in
            guard let watcher, self?.widthWatcher === watcher, isCurrent() else { return }
            let width = NSScreen.activeMenuBarScreenOrMain.map { Double($0.frame.width) }
            send(.width(token: token, points: width))
        }
        watcher.onChange = read
        watcher.start()
        watcher.observationTasks.append(NotificationCenter.default.eventsTask(named: NSApplication.didChangeScreenParametersNotification) { read() })
        watcher.observationTasks.append(NSWorkspace.shared.notificationCenter.eventsTask(named: NSWorkspace.screensDidWakeNotification) { read() })
        read()
    }
}
