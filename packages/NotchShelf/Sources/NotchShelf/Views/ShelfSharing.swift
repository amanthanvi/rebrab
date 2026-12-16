//
//  ShelfSharing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import Quartz

/// AirDrop, the share picker and Quick Look for shelf files, from the tray's nonactivating panel.
///
/// Testing a nonactivating panel showed the share picker
/// works from the panel, and AirDrop only partly: its window gets no keyboard focus, and Cancel
/// reports `didShare`. So nothing here reads a share's outcome, a share never takes a file off the
/// shelf, and AirDrop, from the menu or chosen in the picker, gets no source window, so its sheet
/// never attaches to the panel over the notch. The picker's popover and Quick Look are child
/// windows of the panel while they show, which keeps the tray open under them.
@MainActor
enum ShelfSharing {
    /// Opens the share picker under `view` (NS-SHELF-009).
    static func share(_ urls: [URL], from view: NSView) {
        guard !urls.isEmpty else { return }
        let picker = NSSharingServicePicker(items: urls)
        let delegate = PickerDelegate(anchor: view)
        picker.delegate = delegate
        PickerDelegate.showing = delegate
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// Returns whether AirDrop took the request, never whether a device received it (NS-SHELF-006).
    static func airDrop(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else { return false }
        AirDropRelay.shared.perform(service, with: urls)
        return true
    }

    /// Opens Quick Look on a file (NS-SHELF-008), as a child window of the view's panel.
    static func quickLook(_ url: URL, from view: NSView) -> Bool {
        ShelfQuickLook.shared.show(url, over: view.window)
    }
}

/// The share picker's delegate, kept while the picker is up. Every service it hands out reports to
/// the relay, which gives none of them a source window.
@MainActor
private final class PickerDelegate: NSObject, NSSharingServicePickerDelegate {
    static var showing: PickerDelegate?
    private weak var anchor: NSView?

    init(anchor: NSView) {
        self.anchor = anchor
    }

    nonisolated func sharingServicePicker(_: NSSharingServicePicker, delegateFor _: NSSharingService) -> (any NSSharingServiceDelegate)? {
        MainActor.assumeIsolated { AirDropRelay.shared }
    }

    nonisolated func sharingServicePicker(_: NSSharingServicePicker, didChoose _: NSSharingService?) {
        MainActor.assumeIsolated {
            // The popover is gone: the Island looks again at where the pointer is.
            anchor?.tryToPerform(IslandMessage.recheckPointer, with: anchor)
            if PickerDelegate.showing === self {
                PickerDelegate.showing = nil
            }
        }
    }
}

/// Keeps a service alive while its window is up, and gives it no source window. Its outcome is
/// never trusted.
@MainActor
final class AirDropRelay: NSObject, NSSharingServiceDelegate {
    static let shared = AirDropRelay()
    private var services: [NSSharingService] = []

    func perform(_ service: NSSharingService, with urls: [URL]) {
        service.delegate = self
        services.append(service)
        service.perform(withItems: urls)
    }

    nonisolated func sharingService(_: NSSharingService, sourceWindowForShareItems _: [Any], sharingContentScope _: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        nil
    }

    nonisolated func sharingService(_ service: NSSharingService, didShareItems _: [Any]) {
        let id = ObjectIdentifier(service)
        MainActor.assumeIsolated { release(id) }
    }

    nonisolated func sharingService(_ service: NSSharingService, didFailToShareItems _: [Any], error _: any Error) {
        let id = ObjectIdentifier(service)
        MainActor.assumeIsolated { release(id) }
    }

    private func release(_ id: ObjectIdentifier) {
        services.removeAll { ObjectIdentifier($0) == id }
    }
}

/// Quick Look's shared panel, fed one file directly, since no responder in the tray's panel takes
/// control of it. While it shows it is a child window of the tray's panel, which keeps the tray
/// open; it closes, and lets go of its file, when that file leaves the shelf or the module stops.
@MainActor
final class ShelfQuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = ShelfQuickLook()
    private(set) var url: URL?
    private weak var parent: NSWindow?
    private var closeObserver: (any NSObjectProtocol)?
    private var parentCloseObserver: (any NSObjectProtocol)?

    func show(_ url: URL, over parent: NSWindow?) -> Bool {
        guard let panel = QLPreviewPanel.shared() else { return false }
        self.url = url
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
        if let parent, panel.parent !== parent {
            // Opened from another screen's tray: it leaves that tray first, which then lets go.
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
            self.parent = parent
        }
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated { ShelfQuickLook.shared.detach() }
        }
        // The tray's panel closing takes Quick Look with it.
        parentCloseObserver.map(NotificationCenter.default.removeObserver)
        parentCloseObserver = parent.map { parent in
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { _ in
                MainActor.assumeIsolated { ShelfQuickLook.shared.close() }
            }
        }
        return true
    }

    /// Closes Quick Look if it shows `url`.
    func close(showing url: URL) {
        guard let shown = self.url, shown.standardizedFileURL == url.standardizedFileURL else { return }
        close()
    }

    /// Closes Quick Look, whatever it shows, and lets go of it.
    func close() {
        guard url != nil else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.close()
        }
        detach()
    }

    private func detach() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() {
            if panel.dataSource === self {
                panel.dataSource = nil
            }
            parent?.removeChildWindow(panel)
        }
        let window = parent
        parent = nil
        url = nil
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = nil
        parentCloseObserver.map(NotificationCenter.default.removeObserver)
        parentCloseObserver = nil
        // The tray looks again at where the pointer is.
        window?.contentView?.tryToPerform(IslandMessage.recheckPointer, with: nil)
    }

    nonisolated func numberOfPreviewItems(in _: QLPreviewPanel?) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_: QLPreviewPanel?, previewItemAt _: Int) -> (any QLPreviewItem)? {
        MainActor.assumeIsolated { url as NSURL? }
    }
}
