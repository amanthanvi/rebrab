//
//  GroupsSetAsideProtection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Whether profiles' saved groups are protected after a Set Aside that left no groups (#460: B1, B-R1, S1). While it's on,
/// the group manager gives no readableSnapshot, as while its store was unreadable, so a profile kept live at launch
/// isn't saved with none. A marker beside the groups keeps it across launches; the first change to the groups ends it.
/// The retained-snapshot prune doesn't read readableSnapshot: it saves nothing over a profile (MenuBarControlSession, #478).
struct GroupsSetAsideProtection {
    /// Saved beside the groups while the protection holds, and read at launch only while none are stored.
    static let key = "MenuBarItemGroupManager.setAsideLeftNone"

    private(set) var isOn = false
    /// It ended this launch, from the Set Aside's none: an undo or a take-back to none brings it back (S1).
    private var endedThisLaunch = false

    /// At launch: on while no groups are stored and the marker is there. Groups stored since (another build's) end it.
    mutating func load(groupsStored: Bool, in defaults: UserDefaults?) {
        if !groupsStored {
            isOn = defaults?.bool(forKey: Self.key) == true
        } else if defaults?.object(forKey: Self.key) != nil {
            defaults?.removeObject(forKey: Self.key)
        }
    }

    /// No groups to protect profiles from: the marker first, then the flag.
    mutating func start(in defaults: UserDefaults?) {
        defaults?.set(true, forKey: Self.key)
        isOn = true
    }

    /// The changed groups are saved: profiles' groups are no longer protected, now or at the next launch.
    mutating func end(in defaults: UserDefaults?) {
        guard isOn else { return }
        defaults?.removeObject(forKey: Self.key)
        isOn = false
        endedThisLaunch = true
    }

    /// Whether putting set back over current brings the protection back: an undo or a take-back to the none it ended from.
    /// An ordinary edit to no groups never does, nor anything on a launch whose groups were readable.
    func reinstates(restoring set: MenuBarItemGroupSet, over current: MenuBarItemGroupSet) -> Bool {
        endedThisLaunch && !isOn && set == .empty && current != .empty
    }
}
