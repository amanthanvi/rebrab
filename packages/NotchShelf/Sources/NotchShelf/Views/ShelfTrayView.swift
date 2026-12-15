//
//  ShelfTrayView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// Whether a drag the page would take is over it.
@MainActor
@Observable
final class ShelfDropState {
    var isTargeted = false
    var isAirDropTargeted = false
}

/// The shelf's tray page, its drop window: the files on the shelf, and the whole page as a drop
/// target (NS-SHELF-001). A drag that reaches the notch opens the tray on this page
/// (NS-SHELF-002), and an AirDrop target sits beside the files while that setting is on.
struct ShelfTrayView: View {
    let model: ShelfModel
    @State private var drop = ShelfDropState()

    var body: some View {
        ZStack {
            ShelfDropArea(model: model, state: drop)
            VStack(spacing: 10) {
                if model.items.isEmpty {
                    Label("Drop files here to keep them close", systemImage: "tray.and.arrow.down")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                } else {
                    HStack(spacing: 8) {
                        ForEach(model.items) { item in
                            ShelfTile(item: item, model: model, state: drop)
                                .frame(width: ShelfTileView.size.width, height: ShelfTileView.size.height)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack {
                    Text(retentionNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                    Spacer()
                    if model.showsAirDrop {
                        ShelfAirDropTarget(state: drop)
                            .frame(width: 112, height: 26)
                    }
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(drop.isTargeted ? 0.6 : 0), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Shelf"))
    }

    private var retentionNote: String {
        switch model.retention {
        case .hour: String(localized: "Files stay for an hour. Option-click × to remove one.")
        case .day: String(localized: "Files stay for a day. Option-click × to remove one.")
        case .week: String(localized: "Files stay for a week. Option-click × to remove one.")
        case .month: String(localized: "Files stay for 30 days. Option-click × to remove one.")
        }
    }
}

/// The page's drop target, behind everything else on it.
private struct ShelfDropArea: NSViewRepresentable {
    let model: ShelfModel
    let state: ShelfDropState

    func makeNSView(context _: Context) -> ShelfDropTargetView {
        let view = ShelfDropTargetView(handler: .shelf(model, state: state))
        // The page's empty space opens and closes the tray, as the tray's background does.
        view.passesBackgroundClicks = true
        return view
    }

    func updateNSView(_: ShelfDropTargetView, context _: Context) {}
}

/// A file's tile, an AppKit view so it can be a drag source that hears how its drag ended.
private struct ShelfTile: NSViewRepresentable {
    let item: ShelfItem
    let model: ShelfModel
    let state: ShelfDropState

    func makeNSView(context _: Context) -> ShelfTileView {
        ShelfTileView(item: item, model: model, handler: .shelf(model, state: state))
    }

    func updateNSView(_ view: ShelfTileView, context _: Context) {
        view.update(item: item)
    }
}

/// The AirDrop target: files dropped on it open the AirDrop window (NS-SHELF-006). It takes files
/// on disk only, never a shelf tile, so sending a file never takes it off the shelf.
private struct ShelfAirDropTarget: NSViewRepresentable {
    let state: ShelfDropState

    func makeNSView(context _: Context) -> NSView {
        let handler = ShelfDropHandler()
        handler.takesPromises = false
        handler.onFiles = { urls in
            ShelfSharing.airDrop(urls)
            return true
        }
        handler.onTargeted = { state.isAirDropTargeted = $0 }
        let size = CGSize(width: 112, height: 26)
        let view = ShelfDropTargetView(handler: handler, frame: CGRect(origin: .zero, size: size))
        let label = NSHostingView(rootView: AirDropLabel(state: state))
        label.sizingOptions = []
        // Kept at the target's bounds by ShelfDropTargetView.layout().
        label.frame = view.bounds
        view.addSubview(label)
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel(String(localized: "AirDrop: drop files here to send them"))
        return view
    }

    func updateNSView(_: NSView, context _: Context) {}
}

private struct AirDropLabel: View {
    let state: ShelfDropState

    var body: some View {
        Label("AirDrop", systemImage: "dot.radiowaves.up.forward")
            .font(.caption)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(state.isAirDropTargeted ? 0.3 : 0.12), in: Capsule())
            .allowsHitTesting(false)
    }
}

extension ShelfDropHandler {
    /// The shelf's own handler: files become bookmarks, promises are received into the folder.
    static func shelf(_ model: ShelfModel, state: ShelfDropState) -> ShelfDropHandler {
        let handler = ShelfDropHandler()
        handler.onFiles = { [weak model] urls in (model?.add(fileURLs: urls) ?? 0) > 0 }
        handler.onPromises = { [weak model] receivers in
            model?.receive(receivers)
            return model != nil
        }
        handler.onTargeted = { state.isTargeted = $0 }
        return handler
    }
}
