//
//  ClipboardModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// Switching on the module makes its controls available. Capture requires a
/// separate, current acknowledgment and an unlocked console session.
@MainActor
public final class ClipboardModule: NotchModule {
    public static let moduleID: ModuleID = "clipboard"
    public let permissions: [NotchPermission] = [.pasteboard, .accessibility]

    private let makeHistory: (NotchModuleContext) -> ClipboardHistory
    private let live: Bool
    private var listener: ClipboardSession?
    private var provider: ClipboardSearch?
    private var history: ClipboardHistory?

    public init() {
        live = true
        makeHistory = { ClipboardHistory(context: $0, store: .local(), io: .system(), session: ClipboardSession.unlocked) }
    }

    init(makeHistory: @escaping (NotchModuleContext) -> ClipboardHistory) {
        live = false
        self.makeHistory = makeHistory
    }

    public func start(context: NotchModuleContext) throws {
        stop()
        let model = makeHistory(context)
        history = model
        provider = ClipboardSearch(history: model)
        if live {
            listener = ClipboardSession(history: model)
            listener?.start()
        }
        model.start(live: live)
        listener?.activated()
        context.log(.info, "Clipboard controls ready")
    }

    public func stop() {
        listener?.stop()
        listener = nil
        history?.stop()
        history = nil
        provider = nil
    }

    public func compactView(for activity: ActivityID, lane _: ActivityLane) -> AnyView? {
        guard activity.module == id else { return nil }
        return AnyView(Image(systemName: "doc.on.clipboard").foregroundStyle(.white))
    }

    public func settingsView() -> AnyView? {
        guard let history else { return nil }
        return AnyView(ClipboardSettingsView(history: history))
    }

    /// Deletion is still available when the suite or the module is off.
    /// Constructing this view opens neither the store nor the pasteboard.
    public static func inactiveSettingsView() -> AnyView {
        AnyView(InactiveClipboardSettings())
    }

    public var trayPage: NotchTrayPage? {
        guard let history else { return nil }
        return NotchTrayPage(id: id, title: String(localized: "Clipboard"), systemImage: "doc.on.clipboard") {
            AnyView(ClipboardBrowserView(history: history, tray: true))
        }
    }

    public var searchProviders: [any NotchSearchProvider] {
        guard history?.available == true, let provider else { return [] }
        return [provider]
    }

    public var hotkeyActions: [NotchHotkeyAction] {
        [
            NotchHotkeyAction(id: "openClipboard", title: String(localized: "Open Clipboard History")) { [weak self] in
                self?.open()
            },
        ]
    }

    public var menuCommands: [NotchMenuCommand] {
        guard history?.available == true else { return [] }
        return hotkeyActions.map { NotchMenuCommand(id: $0.id, title: $0.title, perform: $0.perform) }
    }

    private func open() {
        // Before consent this page only explains where to enable recording.
        // Opening it mustn't enable collection or reach through a session lock.
        guard let history, history.running, history.unlocked, history.session() else { return }
        history.context.toggleOwnPage()
    }
}

/// A lock notification revokes authority immediately. Unlock always checks
/// the session dictionary again, even if another process sent the notification.
@MainActor
final class ClipboardSession: NSObject {
    private weak var history: ClipboardHistory?
    private var foreground: String?
    private static let locked = Notification.Name("com.apple.screenIsLocked")
    private static let resumed = Notification.Name("com.apple.screenIsUnlocked")

    init(history: ClipboardHistory) {
        self.history = history
    }

    nonisolated static func unlocked() -> Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any],
              info[kCGSessionOnConsoleKey as String] as? Bool == true else { return false }
        guard let lock = info["CGSSessionScreenIsLocked"] else { return true }
        return lock as? Bool == false
    }

    func start() {
        let distributed = DistributedNotificationCenter.default()
        for name in [Self.locked, Self.resumed] {
            distributed.addObserver(self, selector: #selector(received(_:)), name: name, object: nil, suspensionBehavior: .deliverImmediately)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.didActivateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(received(_:)), name: name, object: nil)
        }
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        history = nil
        foreground = nil
    }

    @objc private nonisolated func received(_ note: Notification) {
        let name = note.name
        if Thread.isMainThread {
            MainActor.assumeIsolated { handle(name) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.handle(name) }
        }
    }

    private func handle(_ name: Notification.Name) {
        switch name {
        case Self.locked, NSWorkspace.sessionDidResignActiveNotification:
            foreground = nil
            history?.setUnlocked(false)
        case Self.resumed, NSWorkspace.sessionDidBecomeActiveNotification:
            history?.setUnlocked(true)
            activated()
        default:
            activated()
        }
    }

    func activated() {
        guard let history, history.available else { return }
        let app = NSWorkspace.shared.frontmostApplication
        if let target = PasteTarget(application: app) { history.target = target }
        history.schedule(previousApp: foreground)
        foreground = app?.bundleIdentifier
    }
}
