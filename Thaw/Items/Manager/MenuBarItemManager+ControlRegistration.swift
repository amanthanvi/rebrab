//
//  MenuBarItemManager+ControlRegistration.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// Where Rebrab's own icon stands in a scan: in the walk, in the walk but not drawn, folded into macOS's overflow (registered with
/// MenuBarAgent, drawn left of its chevron, listed by no app's tree), not registered yet, or never registered by the time settling
/// ended (#126).
nonisolated enum ControlRegistration: Equatable, Sendable {
    case listed
    /// In the walk with its frame parked off the bar (x = -1, or no size): registered, and macOS chooses not to draw it, as while
    /// Standard hiding hides anything and Rebrab runs from outside /Applications. A read-only state: it never sets
    /// `areControlItemsMissing`, so the icon placement never runs, since no write to the table brings the icon back.
    case parked
    case folded
    /// Not registered with MenuBarAgent yet: startup settling, or a transient miss (MenuBarAgent restarted) with a cache to keep.
    case unregistered
    /// Settling is over and MenuBarAgent never registered the icon (a full bar has no room for a new item): the items publish
    /// without it, and keep publishing while it stays absent.
    case absent

    /// The state of a scan. An unregistered icon is a startup wait until settling ends; then, with nothing published yet, the
    /// items publish without it, and they keep doing so (`wasAbsent`) or the first cache would go stale. With a cache already
    /// published, a missing icon is a transient miss (MenuBarAgent restarted) and the last-good cache stays.
    static func resolve(iconListed: Bool, iconParked: Bool = false, folded: Bool, isSettling: Bool, hasPublishedCache: Bool, wasAbsent: Bool) -> ControlRegistration {
        if iconListed { return iconParked ? .parked : .listed }
        if folded { return .folded }
        if wasAbsent { return .absent }
        return !isSettling && !hasPublishedCache ? .absent : .unregistered
    }

    /// Whether the icon's frame in the walk is macOS's parked one: x = -1 (where it puts an item it doesn't draw), or no size. Only
    /// that frame: an icon on a bar that has slid away (auto-hide, full screen) keeps its x and size, and is drawn when the bar is.
    static func isParked(iconFrame: CGRect) -> Bool {
        iconFrame.origin.x == -1 || iconFrame.width <= 0 || iconFrame.height <= 0
    }

    /// Whether the scan publishes though the walk lacks the icon.
    var publishesWithoutIcon: Bool {
        self == .folded || self == .absent
    }

    /// Whether `areControlItemsMissing` is set, which is what the icon placement waits for. A folded icon sets it only once
    /// settling has ended, so the placement runs at the point in the sequence it does on any launch: after MenuBarAgent has
    /// finished placing the other apps' items.
    func controlsMissing(isSettling: Bool) -> Bool {
        switch self {
        case .listed, .parked: false
        case .folded: !isSettling
        case .unregistered: !isSettling
        case .absent: !isSettling
        }
    }

    /// The log line for entering this state, once per change, never per scan.
    func entered(isSettling: Bool) -> (isWarning: Bool, text: String)? {
        switch self {
        case .listed:
            return (false, "cacheItemsRegardless: Rebrab's icon is in the walk again")
        case .parked:
            return (false, "cacheItemsRegardless: Rebrab's icon is registered and in the walk, but macOS isn't drawing it (its frame is off the bar); nothing on the bar brings it back, so it isn't placed")
        case .folded:
            return (false, "cacheItemsRegardless: Rebrab's icon is registered with MenuBarAgent but macOS has folded it into its overflow (the menu bar is full); publishing the items without it")
        case .unregistered where isSettling:
            return (false, "cacheItemsRegardless: Rebrab's icon is not registered with MenuBarAgent yet (startup settling); retaining last-good cache silently")
        case .unregistered:
            return (true, "cacheItemsRegardless: Rebrab's icon (expected tag: \(MenuBarItemTag.visibleControlItem)) is neither on the bar nor folded into the overflow; retaining last-good cache")
        case .absent:
            return (true, "cacheItemsRegardless: Rebrab's icon (expected tag: \(MenuBarItemTag.visibleControlItem)) was never registered with MenuBarAgent (the menu bar has no room for it); publishing the items without it")
        }
    }
}

/// What the UI and the icon placement observe of Rebrab's own controls.
nonisolated struct ControlsState: Equatable, Sendable {
    /// Whether Rebrab's dividers went missing, which the icon placement waits for (ControlRegistration.controlsMissing).
    var isMissing = false
    /// Where the icon stood in the last scan that looked, or nil before one did.
    var registration: ControlRegistration?
}

extension ControlRegistration {
    /// What a scan in state does to the log: the key to remember, and the line when the state differs from the last scan's, never
    /// one per scan. Entering `.listed` is told only after another state; a launch that never lacked the icon logs nothing.
    static func logChange(previous: String?, state: ControlRegistration, isSettling: Bool) -> (key: String, line: (isWarning: Bool, text: String)?) {
        let key = state == .unregistered ? "unregistered:\(isSettling ? "settling" : "settled")" : "\(state)"
        guard previous != key else { return (key, nil) }
        if state == .listed, previous == nil { return (key, nil) }
        if state == .listed, previous == "\(ControlRegistration.parked)" {
            return (key, (false, "cacheItemsRegardless: macOS is drawing Rebrab's icon again"))
        }
        return (key, state.entered(isSettling: isSettling))
    }
}

extension MenuBarItemManager {
    /// Whether Thaw's own dividers went missing from the last enumeration (see `controlsState`).
    var areControlItemsMissing: Bool {
        get { controlsState.isMissing }
        set { controlsState.isMissing = newValue }
    }

    /// Where Rebrab's icon stood in the last scan that looked; the Layout caption follows `.folded`, `.absent` and `.parked`.
    var controlRegistration: ControlRegistration? { controlsState.registration }

    /// Notes the registration state of this scan and logs it only when it differs from the last scan's.
    func noteControlRegistration(_ state: ControlRegistration) {
        if controlsState.registration != state { controlsState.registration = state }
        let change = ControlRegistration.logChange(previous: cacheCycleState.controlRegistrationKey, state: state, isSettling: barSettling.isSettling)
        cacheCycleState.controlRegistrationKey = change.key
        guard let line = change.line else { return }
        if line.isWarning {
            MenuBarItemManager.diagLog.warning(line.text)
        } else {
            MenuBarItemManager.diagLog.info(line.text)
        }
    }

    /// Whether Rebrab's own controls are registered with MenuBarAgent and folded into macOS's overflow, from the scan pass's
    /// shared read of its window (BarObservation, the reader the placement uses): no read on the main actor. False when the
    /// bar couldn't be read.
    func ownControlsAreFolded() -> Bool {
        guard let snapshot = BarObservation.shared.current?.snapshot, !snapshot.items.isEmpty else { return false }
        return MechanismPositionStore.ownControlsFolded(in: snapshot, pid: ProcessInfo.processInfo.processIdentifier)
    }

    /// Where the icon stands in this scan, and whether the scan is a partial one to merge with the last cache. The icon missing
    /// from the walk is either not registered, or folded into macOS's overflow, which the agent's own window tells apart (#126);
    /// it is read only then. It first takes the pass's one read of the bar and the table, off the main actor, which the fold
    /// verdict here, the drawn projection and the folded listing then share (BarObservation).
    func retentionVerdict(for items: [MenuBarItem]) async -> (registration: ControlRegistration, isPartialMerge: Bool) {
        await BarObservation.shared.refresh()
        let icon = items.first { $0.tag.matchesVisibleControlItem }
        let listed = icon != nil
        let registration = ControlRegistration.resolve(
            iconListed: listed,
            iconParked: icon.map { ControlRegistration.isParked(iconFrame: $0.bounds) } ?? false,
            folded: listed ? false : ownControlsAreFolded(),
            isSettling: barSettling.isSettling,
            hasPublishedCache: !itemCache.managedItems.isEmpty,
            wasAbsent: controlRegistration == .absent
        )
        let partial = MenuBarBackendProvider.current.shouldRetainLastGoodCache(
            snapshotItems: items,
            previousCachedItems: itemCache.managedItems,
            withoutIcon: registration.publishesWithoutIcon
        )
        return (registration, partial)
    }
}
