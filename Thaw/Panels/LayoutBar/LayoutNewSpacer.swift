//
//  LayoutNewSpacer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI

/// The chip is a button too. AppKit keeps the drag local, so an external pasteboard cannot create status items.
struct LayoutNewSpacer: NSViewRepresentable {
    @Environment(\.revealLockPresentationID) private var presentationID
    let appState: AppState

    func makeNSView(context _: Context) -> LayoutSpacerButton {
        let button = LayoutSpacerButton()
        button.appState = appState
        button.presentationID = presentationID
        button.title = MenuBarSpacerManager.addActionName
        button.image = NSImage(systemSymbolName: "arrow.left.and.right", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.toolTip = String(localized: "Drag to place a new spacer in a section, or click to add one to Visible.")
        button.target = button
        button.action = #selector(LayoutSpacerButton.addToVisible)
        return button
    }

    func updateNSView(_ button: LayoutSpacerButton, context _: Context) {
        button.appState = appState
        button.presentationID = presentationID
        button.isEnabled = appState.spacerManager.canEdit && appState.menuBarManager.layoutHold == nil
    }

    /// Both Add buttons belong to their own Layout window. The commit checks that window's current grant.
    static func addToVisible(appState: AppState, presentationID: UUID?, undoManager: UndoManager) {
        guard !LayoutHeldRefusal.refuses(appState), appState.spacerManager.canEdit else { return }
        let added = RevealLockPresentationScope.$activeID.withValue(presentationID) {
            appState.spacerManager.addSpacer(undoManager: undoManager)
        }
        if added == nil {
            appState.layoutFeedback.post(.init(
                title: String(localized: "Couldn’t add spacer"),
                message: String(localized: "Unlock the section in this window and try again."),
                namesNothing: true
            ))
        }
    }
}

final class LayoutSpacerButton: NSButton, NSDraggingSource {
    weak var appState: AppState?
    var presentationID: UUID?
    private var press: NSPoint?

    @objc func addToVisible() {
        guard let appState else { return }
        LayoutNewSpacer.addToVisible(appState: appState, presentationID: presentationID, undoManager: appState.layoutUndo)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        press = event.locationInWindow
        highlight(true)
    }

    override func mouseUp(with event: NSEvent) {
        highlight(false)
        guard press != nil else { return }
        press = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) { addToVisible() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, isEnabled else { return }
        let location = event.locationInWindow
        guard hypot(location.x - press.x, location.y - press.y) >= 4 else { return }
        self.press = nil
        highlight(false)
        let marker = NSPasteboardItem()
        marker.setData(Data(), forType: .layoutNewSpacer)
        let drag = NSDraggingItem(pasteboardWriter: marker)
        let icon = NSImage(systemSymbolName: "arrow.left.and.right.square", accessibilityDescription: nil)
        let point = convert(location, from: nil)
        drag.setDraggingFrame(CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24), contents: icon)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }
}

extension NSPasteboard.PasteboardType {
    static let layoutNewSpacer = Self("\(Constants.bundleIdentifier).layout-new-spacer")
}

extension LayoutBarContainer {
    /// Accept only a button from this window, rechecking the target's lock after the drag.
    func acceptsNewSpacer(_ button: LayoutSpacerButton) -> Bool {
        guard let appState, appState === button.appState, let window, window === button.window,
              !LayoutHeldRefusal.refuses(appState), appState.spacerManager.canEdit,
              appState.menuBarManager.section(withName: section)?.isEnabled == true
        else { return false }
        return LayoutBar.coveringLockedSection(
            section: section,
            alwaysHiddenEnabled: appState.settings.layout.enableAlwaysHiddenSection,
            locked: appState.menuBarManager.revealGate.lockedSections(for: presentationID)
        ) == nil
    }

    func dropNewSpacer(_ button: LayoutSpacerButton, at point: NSPoint) -> Bool {
        groupDropMarkerX = nil
        guard let appState, acceptsNewSpacer(button) else { return false }
        let index = groupDropDestination(atX: sweepX(at: point)).itemIndex
        let order = LayoutBarPaddingView.layoutItemsForPersistence(from: arrangedViews).map(\.uniqueIdentifier)
        return RevealLockPresentationScope.run(in: self) {
            appState.spacerManager.addSpacer(in: section, at: index, order: order, undoManager: appState.layoutUndo) != nil
        }
    }
}
