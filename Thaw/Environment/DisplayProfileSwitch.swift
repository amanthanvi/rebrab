//
//  DisplayProfileSwitch.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension ProfileDisplaySet {
    @MainActor static func current() -> Self? {
        let screens = NSScreen.managedScreens
        var displays = [Display]()
        for screen in screens {
            guard let id = Bridging.getDisplayUUIDString(for: screen.displayID) else { return nil }
            displays.append(Display(id: id, name: screen.localizedName))
        }
        return Self(displays)
    }
}

/// What the resolveProfile step reads from the profile manager and asks of it.
@MainActor
protocol DisplayProfileTarget: AnyObject {
    var profiles: [ProfileMetadata] { get }
    var activeProfileID: UUID? { get }
    var focusFilterActive: Bool { get }
    func applyResolvedDisplayProfile(_ match: DisplayProfileResolution.Match)
    func reconcileDisplayEpisode(displayUUID: String?, connectedUUIDs: Set<String>?)
}

extension DisplayProfileTarget {
    func reconcileDisplayEpisode(displayUUID _: String?, connectedUUIDs _: Set<String>?) {}
}

extension ProfileManager: DisplayProfileTarget {}

/// Remember both the owning display and the combination at the last complete settle.
@MainActor
final class DisplayProfileSwitch {
    private(set) var lastDisplayUUID: String?
    private(set) var lastConnectedUUIDs: Set<String>?
    private var leftLastCombination = false
    private(set) weak var ownerWatcher: ActiveMenuBarDisplayWatcher?

    init(displayUUID: String?, connectedUUIDs: Set<String>? = nil) {
        if let displayUUID, connectedUUIDs?.contains(displayUUID) != false {
            lastDisplayUUID = displayUUID
            lastConnectedUUIDs = connectedUUIDs
        }
    }

    /// WindowServer can transfer the menu bar without posting a screen change. Listen only
    /// when a connected display can claim a profile. Topology changes stay with the settle.
    func watchOwners(
        using watcher: ActiveMenuBarDisplayWatcher,
        on target: some DisplayProfileTarget,
        enabled: @escaping () -> Bool,
        settling: @escaping () -> Bool,
        connected: @escaping () -> Set<String>?,
        place: @escaping () -> (spaceKey: String?, displayUUID: String?)
    ) {
        ownerWatcher = watcher
        watcher.profileMoves.needed = { [weak target] in
            guard enabled(), let target, target.profiles.contains(where: { $0.associatedDisplayUUID != nil }),
                  let ids = connected(), ids.count > 1,
                  !target.profiles.contains(where: { $0.associatedDisplaySet?.identifiers == ids }) else { return false }
            return target.profiles.contains { $0.associatedDisplayUUID.map(ids.contains) == true }
        }
        watcher.profileMoves.record = { [weak self, weak target] initial in
            guard let self, let target, enabled(), initial || !settling(),
                  let ids = connected(), ids == lastConnectedUUIDs || (initial && lastConnectedUUIDs == nil) else { return false }
            let current = place()
            guard let owner = current.displayUUID, ids.contains(owner) else { return false }
            if initial {
                // Enabling a binding is not itself a move. Do not replay a move made while disabled.
                lastDisplayUUID = owner
                lastConnectedUUIDs = ids
                target.reconcileDisplayEpisode(displayUUID: owner, connectedUUIDs: ids)
            } else {
                settle(displayUUID: owner, activeSpaceKey: current.spaceKey, connectedUUIDs: ids, on: target)
            }
            return true
        }
        watcher.updateTimer()
    }

    /// A display reached while Focus or a Space wins still counts as reached. Keep the
    /// last complete reading while the window server is publishing a new arrangement.
    func settle(displayUUID: String?, activeSpaceKey: String?, connectedUUIDs: Set<String>? = nil, on target: some DisplayProfileTarget) {
        guard connectedUUIDs?.isEmpty != true else { return }
        if let displayUUID, connectedUUIDs?.contains(displayUUID) == false { return }
        if connectedUUIDs == nil, target.profiles.contains(where: { $0.associatedDisplaySet != nil }) { return }
        target.reconcileDisplayEpisode(displayUUID: displayUUID, connectedUUIDs: connectedUUIDs)
        if let previous = lastDisplayUUID, connectedUUIDs?.contains(previous) == false { lastDisplayUUID = nil }
        guard let displayUUID else {
            // An unplug can be complete before macOS has chosen the new menu bar owner.
            // Redocking directly from there still starts a new display episode.
            if let connectedUUIDs, connectedUUIDs != lastConnectedUUIDs { leftLastCombination = true }
            return
        }
        let situation = DisplayProfileResolution.Situation(
            displayUUID: displayUUID,
            previousDisplayUUID: lastDisplayUUID,
            connectedUUIDs: connectedUUIDs,
            previousConnectedUUIDs: leftLastCombination && connectedUUIDs == lastConnectedUUIDs ? nil : lastConnectedUUIDs,
            activeSpaceKey: activeSpaceKey,
            focusFilterActive: target.focusFilterActive,
            activeProfileID: target.activeProfileID
        )
        lastDisplayUUID = displayUUID
        leftLastCombination = false
        if let connectedUUIDs { lastConnectedUUIDs = connectedUUIDs }
        guard let match = DisplayProfileResolution.resolve(situation, profiles: target.profiles) else { return }
        target.applyResolvedDisplayProfile(match)
    }
}
