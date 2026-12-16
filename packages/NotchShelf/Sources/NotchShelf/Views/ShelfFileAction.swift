//
//  ShelfFileAction.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

enum ShelfIssue {
    case file
    case airDrop

    var message: String {
        switch self {
        case .file: String(localized: "Couldn’t open this file. Try again.")
        case .airDrop: String(localized: "AirDrop couldn’t start. Try again.")
        }
    }
}

enum ShelfFileAction: Int, CaseIterable {
    case open, quickLook, share, airDrop, reveal, remove

    var title: String {
        switch self {
        case .open: String(localized: "Open")
        case .quickLook: String(localized: "Quick Look")
        case .share: String(localized: "Share…")
        case .airDrop: String(localized: "Send with AirDrop")
        case .reveal: String(localized: "Show in Finder")
        case .remove: String(localized: "Remove from Shelf")
        }
    }
}

/// The handoff to other apps and system panels, replaceable for off-window checks.
@MainActor
struct ShelfFileServices {
    var open: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var quickLook: @MainActor (URL, NSView) -> Bool = ShelfSharing.quickLook
    var share: @MainActor ([URL], NSView) -> Void = ShelfSharing.share
    var airDrop: @MainActor ([URL]) -> Bool = ShelfSharing.airDrop
    var reveal: @MainActor ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
}

extension ShelfModel {
    /// Whether the default app accepted the request (NS-SHELF-007).
    @discardableResult
    public func open(_ item: ShelfItem) -> Bool {
        guard let item = currentItem(item.id) else { return false }
        let opened = storage.withAccess(to: item) { services.open($0) } == true
        issue = opened ? nil : .file
        return opened
    }

    /// AirDrop is also available from a file's menu when the separate drop target is hidden.
    func sendWithAirDrop(_ urls: [URL]) -> Bool {
        guard !isStopped, !urls.isEmpty else { return false }
        let accepted = services.airDrop(urls)
        issue = accepted ? nil : .airDrop
        return accepted
    }

    private func preview(_ item: ShelfItem, from view: NSView) -> Bool {
        guard let url = url(for: item), services.quickLook(url, view) else {
            issue = .file
            return false
        }
        return true
    }

    func perform(_ action: ShelfFileAction, on id: UUID, from view: NSView) -> Bool {
        guard let item = currentItem(id) else { return false }
        issue = nil
        // A missing bookmark can still be removed.
        switch action {
        case .open: return open(item)
        case .remove: remove(id)
        case .quickLook: return preview(item, from: view)
        case .share:
            guard let url = url(for: item) else { return false }
            services.share([url], view)
        case .airDrop:
            guard let url = url(for: item) else { return false }
            return sendWithAirDrop([url])
        case .reveal:
            guard let url = url(for: item) else { return false }
            services.reveal([url])
        }
        return true
    }
}
