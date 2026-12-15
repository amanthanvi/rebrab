//
//  LayoutItemListActions.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import UniformTypeIdentifiers

/// The list's keyboard moves. Each is one batch through the bars' move path, so refusals and undo
/// match a drag, and the moved items stay selected so the next key works on them too.
@MainActor
struct LayoutItemListActions {
    let selection: LayoutSelectionModel
    let appState: AppState
    /// Gets the moved items once a move lands.
    var onMoved: @MainActor ([String]) -> Void = { _ in /* Nothing more to do by default. */ }

    /// The section the whole selection is in, when it is in one.
    var selectedSection: MenuBarSectionName? {
        let sections = selection.selection.sections
        return sections.count == 1 ? sections.first : nil
    }

    func nudge(left: Bool) {
        guard let section = selectedSection, let entries = LayoutBatchMoveExecutor.snapshot(appState: appState).sections[section], let placement = LayoutItemListPlacement.nudge(selection.orderedItemIDs, in: entries, left: left)
        else {
            return
        }
        LayoutSelectionActions(selection: selection, appState: appState).move(to: section, placement: placement, keepsSelection: true, onMoved: onMoved)
    }

    func moveToAdjacentSection(up: Bool) {
        let destinations = MenuBarSearchItemActions.moveDestinations(appState: appState)
        guard let section = selectedSection, let target = LayoutItemListPlacement.adjacent(to: section, up: up, destinations: destinations)
        else {
            return
        }
        LayoutItemVisibility.moveSelection(to: target, selection: selection, appState: appState, keepsSelection: true, onMoved: onMoved)
    }

    func moveToSection(number: Int) {
        let destinations = MenuBarSearchItemActions.moveDestinations(appState: appState)
        guard !selection.orderedItemIDs.isEmpty, let target = LayoutItemListPlacement.numbered(number, destinations: destinations), target != selectedSection
        else {
            return
        }
        LayoutItemVisibility.moveSelection(to: target, selection: selection, appState: appState, keepsSelection: true, onMoved: onMoved)
    }
}

/// Selection drags carry a one-use token for their exact items (`LayoutDragSessionRegistry`), for the bars, list and
/// Groups tab, which take the items from the token alone (06#4).
@MainActor
enum LayoutItemListDrop {
    /// Declared in Info.plist: SwiftUI drops on macOS only match a declared type.
    static let type = UTType(exportedAs: NSPasteboard.PasteboardType.layoutBarSelection.rawValue, conformingTo: .data)

    /// What a drag of rowID carries: the selection when the row is in it, otherwise the row alone,
    /// which it selects so the bars show what is moving. A row that can't be selected carries nothing.
    static func provider(
        for rowID: String,
        in section: MenuBarSectionName,
        selection: LayoutSelectionModel,
        sessions: LayoutDragSessionRegistry = .shared
    ) -> NSItemProvider {
        if !selection.contains(rowID) {
            selection.click(rowID, in: section, kind: .replace)
        }
        let provider = NSItemProvider()
        guard selection.contains(rowID), let payload = sessions.begin(selection.orderedItemIDs, from: selection) else { return provider }
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(payload, nil)
            return nil
        }
        return provider
    }

    /// Reads the dropped drag and hands its items to a list that still edits the same bar.
    static func load(
        _ providers: [NSItemProvider],
        selection: LayoutSelectionModel,
        editableTarget: @escaping @MainActor () -> LayoutEditTarget.DropIdentity?,
        sessions: LayoutDragSessionRegistry = .shared,
        appState: AppState?,
        perform: @escaping @MainActor ([String]) async -> Void
    ) -> Bool {
        guard let target = editableTarget(),
              let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) })
        else {
            return false
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
            deliver(data, error: error, selection: selection, acceptedOn: target, editableTarget: editableTarget, sessions: sessions, appState: appState, perform: perform)
        }
        return true
    }

    /// Hands what the provider read to finish, as an explicit edit. A read that failed, even one that came with data,
    /// or that has no data hands nothing over. Returns finish's task.
    @discardableResult
    nonisolated static func deliver(
        _ data: Data?,
        error: (any Error)?,
        selection: LayoutSelectionModel,
        acceptedOn target: LayoutEditTarget.DropIdentity,
        editableTarget: @escaping @MainActor () -> LayoutEditTarget.DropIdentity?,
        sessions: LayoutDragSessionRegistry,
        appState: AppState?,
        perform: @escaping @MainActor ([String]) async -> Void
    ) -> Task<Void, Never>? {
        guard error == nil, let data else { return nil }
        return ExplicitLayoutEdit.perform {
            Task { @MainActor in
                await finish(data, selection: selection, acceptedOn: target, editableTarget: editableTarget, sessions: sessions, appState: appState, perform: perform)
            }
        }
    }

    /// After the mouse is up, and only on the bar the drop was accepted on, takes the drag's own items from its token.
    /// SwiftUI doesn't show the list the drag's source, so it takes a bar's token from any (a known limit).
    /// While the saved layout is held, the drop is refused before the token is taken, which then goes unused (#474).
    static func finish(
        _ payload: Data,
        selection: LayoutSelectionModel,
        acceptedOn target: LayoutEditTarget.DropIdentity,
        editableTarget: @MainActor () -> LayoutEditTarget.DropIdentity?,
        waitForMouseUp: @MainActor () async -> Void = { await afterMouseUp() },
        sessions: LayoutDragSessionRegistry = .shared,
        appState: AppState?,
        perform: @MainActor ([String]) async -> Void
    ) async {
        await waitForMouseUp()
        guard editableTarget() == target, !LayoutHeldRefusal.refuses(appState),
              let ids = sessions.consume(payload, into: selection, source: .unseen)
        else { return }
        await perform(ids)
    }

    /// Returns once no mouse button is down. The drop arrives before the drag's mouse-up is
    /// handled, and a menu bar move started then reaches the store but the bar doesn't follow.
    static func afterMouseUp(pressedButtons: () -> Int = { NSEvent.pressedMouseButtons }) async {
        while pressedButtons() != 0 {
            try? await Task.sleep(for: .milliseconds(30))
        }
        await Task.yield()
    }

    struct Destination {
        let section: MenuBarSectionName
        let beforeRowID: String?

        init(section: MenuBarSectionName, beforeRowID: String? = nil) {
            self.section = section
            self.beforeRowID = beforeRowID
        }

        func command(for ids: [String], in snapshot: LayoutBatchMoveSnapshot) -> LayoutBatchMove? {
            guard !ids.isEmpty, Set(ids).count == ids.count, ids.allSatisfy({ snapshot.entry($0) != nil }),
                  let entries = snapshot.sections[section]
            else { return nil }

            let placement: LayoutBatchMove.Placement
            if let beforeRowID {
                guard let before = LayoutItemListPlacement.drop(Set(ids), before: beforeRowID, in: entries.map(\.id)) else { return nil }
                placement = before
            } else {
                placement = section == .visible ? .start : .end
            }
            return LayoutBatchMove(itemIDs: ids, section: section, placement: placement)
        }
    }

    /// Resolves the original destination in the same snapshot the move planner will use. commit stands in for the
    /// executor's run of that snapshot (tests).
    static func move(
        _ ids: [String],
        to destination: Destination,
        selection: LayoutSelectionModel,
        appState: AppState,
        onMoved: @MainActor ([String]) -> Void,
        commit: LayoutSelectionModel.Mover? = nil
    ) async {
        let executor = LayoutBatchMoveExecutor(appState: appState)
        let snapshot = executor.snapshot()
        guard let command = destination.command(for: ids, in: snapshot) else { return }
        selection.select(ids)
        ThawHaptics.land()
        let actions = LayoutSelectionActions(selection: selection, appState: appState)
        let run = commit ?? { await executor.run($0, in: snapshot) }
        await actions.performMove(command, restoring: selection.restoringMoves(of: ids), keepsSelection: true, onMoved: onMoved, using: run)
    }
}
