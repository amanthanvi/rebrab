//
//  LayoutDashboardModel.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Observation

/// The Layout window's state: which bar it edits and whether the person is on it.
@MainActor
@Observable
final class LayoutDashboardModel {
    private(set) var pin: LayoutTargetPin

    /// The profile in use, shown beside the target. Read each time, so a Space that
    /// applies another profile renames the window while it is open.
    var profileName: String? {
        readProfileName()
    }

    /// The layout history the toolbar's Undo and Redo act on.
    let undo: LayoutUndoState
    /// Organize (MB-SEC-038): puts Layout's order back on the bar. Nil where there's no live bar to write.
    @ObservationIgnored var organize: (@MainActor () -> Void)?
    /// While an Organize runs, so the button can't start a second one.
    var isOrganizing = false

    /// The selection the bars and the item list share.
    let selection = LayoutSelectionModel(onMultiSelect: { FeatureTips.shared.noteMultiSelect() })

    /// The toolbar's filter for the item list.
    var filterText = ""

    /// A view behind the filter field, so the window can tell the filter from other fields.
    @ObservationIgnored weak var filterAnchor: NSView?

    /// Which sections the item list shows.
    var scope = LayoutItemListScope.all

    /// The right pane's tab.
    var sidePane = LayoutDashboardSidePane.Pane.item

    @ObservationIgnored private let readTarget: @MainActor () -> LayoutEditTarget
    @ObservationIgnored private let readProfileName: @MainActor () -> String?
    @ObservationIgnored private var cancellable: AnyCancellable?
    @ObservationIgnored private var isClosed = false
    /// Keeps the opening target while the banner learns labels and Space keys.
    @ObservationIgnored private var dropAnchor: LayoutEditTarget

    init(
        profileName: @escaping @MainActor () -> String? = { nil },
        undoManager: UndoManager = UndoManager(),
        readTarget: @escaping @MainActor () -> LayoutEditTarget,
        changes: some Publisher<Void, Never> = Empty<Void, Never>()
    ) {
        self.readTarget = readTarget
        readProfileName = profileName
        undo = LayoutUndoState(undoManager: undoManager)
        let target = readTarget()
        pin = LayoutTargetPin(target)
        dropAnchor = target
        cancellable = changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
    }

    /// Read the bar again because the Space/display notification may still be queued.
    func editableDropTarget() -> LayoutEditTarget.DropIdentity? {
        guard !isClosed, pin.isEditable else { return nil }
        let current = readTarget()
        guard let identity = current.dropIdentity else { return nil }
        if let pinnedIdentity = dropAnchor.dropIdentity {
            return identity == pinnedIdentity ? identity : nil
        }
        // A window opened before the Space read settled can learn its identity on a new drop.
        guard current.displayID == dropAnchor.displayID, current.isSameBar(as: dropAnchor),
              dropAnchor.spaceKey == nil || current.spaceKey == dropAnchor.spaceKey
        else { return nil }
        dropAnchor = current
        return identity
    }

    func windowDidClose() {
        isClosed = true
    }

    func refresh() {
        pin.observe(readTarget())
    }

    func retargetToCurrent() {
        pin.retargetToCurrent()
        dropAnchor = pin.pinned
    }
}

extension LayoutDashboardModel {
    /// A model on the live menu bar, following Space and display changes.
    static func live(appState: AppState, displayInvalidations: some Publisher<Void, Never>) -> LayoutDashboardModel {
        let model = LayoutDashboardModel(
            profileName: { activeProfileName(appState: appState) },
            undoManager: appState.layoutUndo,
            readTarget: { liveTarget(spaces: appState.spaceDirectory.spaces) },
            changes: DisplayEnvironment.spaceOrDisplayChanges(merging: displayInvalidations)
        )
        model.organize = { [weak model, weak appState] in
            guard let model, let appState else { return }
            organize(model, appState: appState)
        }
        return model
    }

    /// Organize, one at a time. While the saved layout is held it's refused first, as Layout's other moves are: no reorder
    /// and no undo step (#474). run stands in for the live Organize (tests).
    static func organize(
        _ model: LayoutDashboardModel,
        appState: AppState,
        run: @escaping @MainActor (AppState) async -> OrganizeRun.Outcome = { await $0.itemManager.organizeNow(undoManager: $0.layoutUndo) }
    ) {
        guard !model.isOrganizing, !LayoutHeldRefusal.refuses(appState) else { return }
        model.isOrganizing = true
        Task { @MainActor in
            let outcome = await run(appState)
            appState.layoutFeedback.postOrganize(outcome)
            model.undo.refresh()
            model.isOrganizing = false
        }
    }

    /// The profile in use, or nil when profiles are off.
    static func activeProfileName(appState: AppState) -> String? {
        let profiles = appState.profileManager
        guard appState.profilesFeature.isOn, let id = profiles.activeProfileID else { return nil }
        return profiles.profiles.first { $0.id == id }?.name
    }

    /// The active menu bar's display and the Space showing on it.
    static func liveTarget(
        spaces: [Bridging.ManagedSpace],
        readDisplayID: @MainActor (Bool) -> CGDirectDisplayID? = Bridging.getActiveMenuBarDisplayID(fallbackToMainDisplay:),
        readSpaceID: @MainActor () -> CGSSpaceID = Bridging.getActiveSpaceID
    ) -> LayoutEditTarget {
        let activeScreen = readDisplayID(false).flatMap { NSScreen.screen(for: $0) }
        let screen = activeScreen ?? NSScreen.main
        let displayID = screen?.displayID ?? CGMainDisplayID()
        let spaceID = readSpaceID()
        let space = spaces.first { $0.spaceID == spaceID }
        return LayoutEditTarget(
            displayUUID: Bridging.getDisplayUUIDString(for: displayID),
            displayID: displayID,
            sessionSpaceID: activeScreen == nil ? nil : spaceID,
            spaceKey: space?.persistentKey,
            displayName: screen?.localizedName ?? String(localized: "Display"),
            spaceName: SpaceLabels.label(ofSpaceID: spaceID, in: spaces, ownerName: SpaceLabels.liveOwnerName)
        )
    }
}
