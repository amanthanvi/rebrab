//
//  MenuBarItemGroupManager.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Algorithms
import AppKit
import Foundation
import MenuBarModel

/// Owns the persisted MenuBarItemGroupSet and is the app-side entry point
/// for resolving and editing menu bar item groups.
///
/// The pure rules live in MenuBarModel (MenuBarItemGroupSet,
/// MenuBarItemGroupResolver); this type only adds persistence, publishing,
/// and the app-layer conveniences that need live MenuBarItems.
@MainActor
@Observable
final class MenuBarItemGroupManager {
    static let diagLog = DiagLog(category: "MenuBarItemGroupManager")

    /// The authored group state. Every mutation normalizes, publishes, and
    /// persists in one step.
    private(set) var groupSet = MenuBarItemGroupSet.empty

    /// Nil for a scratch manager, which never saves.
    private let defaults: UserDefaults?

    /// Set by `apply(_:)` (a profile), cleared by `takeProfileApplyFlag()`.
    @ObservationIgnored private var changesIncludeProfileApply = false

    /// The folders, set by their setup: an edit that would drop a folder's group is refused (`commit`), and the group
    /// edits that can are routed through the folders' restore first (#300).
    @ObservationIgnored weak var folders: GroupFolders?

    enum LoadState {
        case absent
        case loaded
        case unreadable

        /// The state for public logs.
        var logToken: String {
            switch self {
            case .absent: "absent"
            case .loaded: "loaded"
            case .unreadable: "unreadable"
            }
        }
    }

    /// An unreadable store cannot establish which folders are stale. Observed: Layout's notice follows it (#460).
    private(set) var loadState = LoadState.absent
    /// The unreadable store names a version newer than this build's: open that version to change the groups (#460).
    private(set) var savedByNewerVersion = false
    /// After a Set Aside that left no groups, no readableSnapshot until the groups change (#460).
    @ObservationIgnored private var protection = GroupsSetAsideProtection()

    /// - Parameter defaults: injectable so tests can use an isolated suite
    ///   instead of the app's real preferences. Mirrors
    ///   the section controller's saved-order load.
    init(defaults: UserDefaults = Defaults.store) {
        self.defaults = defaults
        load()
    }

    /// A manager over set that never saves or posts, for predicting what an edit does to the groups (#300).
    init(scratch set: MenuBarItemGroupSet) {
        defaults = nil
        groupSet = set
    }

    // MARK: Persistence

    private var storageKey: String {
        Defaults.Key.menuBarItemGroups.rawValue
    }

    private func load() {
        let stored = defaults?.object(forKey: storageKey)
        protection.load(groupsStored: stored != nil, in: defaults)
        guard let stored else { return }
        guard let data = stored as? Data else {
            Self.diagLog.error("persisted groups have the wrong defaults type")
            loadState = .unreadable
            return
        }

        // Profiles accept older optional fields. Live defaults need an explicit group array to authorize pruning.
        guard let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              document["groups"] is [Any]
        else {
            loadState = .unreadable
            return
        }
        let decoded: MenuBarItemGroupSet
        do {
            decoded = try JSONDecoder().decode(MenuBarItemGroupSet.self, from: data)
        } catch {
            // Deliberately do NOT remove the key: a future build may understand
            // a payload this one cannot, and silently deleting a user's groups
            // is far worse than starting empty for one launch.
            Self.diagLog.error("failed to decode persisted groups, starting empty: \(DiagnosticLogger.errorCode(error))")
            loadState = .unreadable
            return
        }

        guard decoded.version <= MenuBarItemGroupSet.currentVersion else {
            Self.diagLog.notice(
                "persisted groups are version \(decoded.version) > \(MenuBarItemGroupSet.currentVersion); " +
                    "ignoring them this launch and leaving the stored value untouched"
            )
            loadState = .unreadable
            savedByNewerVersion = true
            return
        }

        groupSet = decoded
        loadState = .loaded
        if !decoded.groups.isEmpty || !decoded.suppressedAutomaticNamespaces.isEmpty {
            Self.diagLog.info(
                "loaded \(decoded.groups.count) group(s), " +
                    "\(decoded.suppressedAutomaticNamespaces.count) suppressed namespace(s)"
            )
        }
    }

    private func persist() {
        guard let defaults, loadState != .unreadable else { return }
        // An empty set is the default, so clear the key rather than storing an
        // empty document, that keeps defaults read output honest and makes
        // "never used groups" indistinguishable from "reset groups".
        guard groupSet != .empty else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        do {
            try defaults.set(JSONEncoder().encode(groupSet), forKey: storageKey)
        } catch {
            // Every group edit funnels through here, and all of them are
            // AppKit menu actions with no view to fail into. Unreported, the
            // group stays on screen for this launch and is gone at the next
            // one, which reads as Thaw losing the user's work by itself.
            Self.diagLog.error("failed to encode groups: \(DiagnosticLogger.errorCode(error))")
            let alert = NSAlert()
            alert.messageText = String(localized: "Menu bar groups weren’t saved.")
            alert.informativeText = String(
                localized: "\(error.localizedDescription) The groups are in the menu bar now, but they will not come back after a restart."
            )
            alert.runModal()
        }
    }

    /// Saves updated. Refuses, and returns false, when it would drop a group that's still a folder: those edits go
    /// through the folders' restore first (GroupFolders.dissolving), so one that reaches here was missed, and refusing
    /// it leaves the items concealed in their folder rather than stranded in Hidden without one. A profile's apply
    /// is exempt.
    @discardableResult
    private func commit(_ updated: MenuBarItemGroupSet, exempt: Bool = false) -> Bool {
        guard exempt || loadState != .unreadable else {
            Self.diagLog.warning("refusing a group edit while the saved groups are unreadable")
            return false
        }
        guard updated != groupSet else { return true }
        if !exempt, let folders {
            guard folders.canWrite else { return false }
            let dropped = MenuBarItemGroupSet.droppedGroupIDs(from: groupSet, to: updated).filter { folders.isFolder(.user($0)) }
            guard dropped.isEmpty else {
                Self.refuseDropping(dropped)
                return false
            }
        }
        groupSet = updated
        // Saved before the protection ends, so a crash between the two leaves it on (#460, N1).
        persist()
        protection.end(in: defaults)
        return true
    }

    private static func refuseDropping(_ dropped: Set<UUID>) {
        let ids = dropped.map(\.uuidString).sorted().joined(separator: ", ")
        diagLog.error("refused a group edit that would drop folder \(ids) without putting its items back")
        #if DEBUG
            // A caller not routed through GroupFolders.dissolving. Tests check the refusal itself.
            if NSClassFromString("XCTestCase") == nil, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                assertionFailure("A group edit would drop folder \(ids) without putting its items back (#300)")
            }
        #endif
    }

    // MARK: Resolution

    /// The groups present in an ordered run of live items.
    func resolvedGroups(for items: [MenuBarItem]) -> [ResolvedGroup] {
        MenuBarItemGroupResolver.resolve(tags: items.map(\.tag), groupSet: groupSet)
    }

    /// The group containing item within items, if any.
    func resolvedGroup(containing item: MenuBarItem, in items: [MenuBarItem]) -> ResolvedGroup? {
        guard let index = items.firstIndex(where: { $0.tag == item.tag }) else { return nil }
        return MenuBarItemGroupResolver.group(containing: index, tags: items.map(\.tag), groupSet: groupSet)
    }

    /// A name to show for group, falling back to the owning app when the user
    /// has not named it. Derived rather than stored, so an app rename is picked
    /// up without rewriting the store. A member behind a lock now neither names it nor gives it its app's name; with none
    /// left, the group is called by its size (MB-SEC-056, 02#2).
    func displayName(for group: ResolvedGroup, in items: [MenuBarItem], isScreened: (String) -> Bool) -> String {
        if let name = group.displayName {
            return name
        }
        let members = group.memberIndices.compactMap { items.indices.contains($0) ? items[$0] : nil }.filter { !isScreened($0.uniqueIdentifier) }
        if let owner = members.firstNonNil({ $0.sourceApplication?.localizedName }) {
            return owner
        }
        if let detected = members.first?.autoDetectedName {
            return detected
        }
        return String(localized: "\(group.count) items", comment: "Fallback name for an unnamed item group")
    }

    // MARK: Editing

    /// Creates a group from items. Returns nil when fewer than two distinct
    /// groupable identifiers remain.
    @discardableResult
    func createGroup(name: String?, items: [MenuBarItem]) -> MenuBarItemGroup? {
        let groupable = items.filter { MenuBarItemGrouping.isGroupable($0.tag) }
        var updated = groupSet
        let created = updated.createGroup(
            name: name,
            memberIdentifiers: groupable.map(\.uniqueIdentifier)
        )
        guard created != nil else {
            Self.diagLog.warning(
                "refusing to create a group from \(items.count) item(s): fewer than two are groupable"
            )
            return nil
        }
        guard commit(updated) else { return nil }
        Self.diagLog.info("created group with \(created?.memberIdentifiers.count ?? 0) member(s)")
        return created
    }

    func add(_ item: MenuBarItem, to id: UUID, at index: Int? = nil) {
        guard MenuBarItemGrouping.isGroupable(item.tag) else {
            Self.diagLog.warning("refusing to add non-groupable \(item.logString) to a group")
            return
        }
        var updated = groupSet
        updated.add(item.uniqueIdentifier, to: id, at: index)
        commit(updated)
    }

    func removeMember(_ item: MenuBarItem) {
        removeMemberIdentifier(item.uniqueIdentifier)
    }

    /// Removes a member by identifier, for the case where no live item exists,
    /// the owning app is not running, but the user still wants it out of the
    /// group.
    func removeMemberIdentifier(_ identifier: String) {
        var updated = groupSet
        updated.removeMember(identifier)
        commit(updated)
    }

    /// Dissolves a group. For an automatic cluster this records a suppression so
    /// it does not simply re-derive on the next layout pass.
    func ungroup(_ origin: MenuBarItemGroupOrigin) {
        var updated = groupSet
        switch origin {
        case let .user(id):
            updated.dissolve(id: id)
        case let .automatic(namespace):
            updated.suppressAutomatic(namespace)
        }
        commit(updated)
        Self.diagLog.info("ungrouped \(origin.description)")
    }

    func rename(_ origin: MenuBarItemGroupOrigin, to name: String?, members: [MenuBarItem]) {
        var updated = groupSet
        switch origin {
        case let .user(id):
            updated.rename(id: id, to: name)
        case .automatic:
            // Editing an automatic cluster materializes it into a real user
            // group carrying its current members. Deliberately not done for
            // every cluster at launch: that would freeze the bundle's future
            // items out of their own group forever.
            guard let id = materialize(origin, members: members, in: &updated) else { return }
            updated.rename(id: id, to: name)
        }
        commit(updated)
    }

    /// The stored group origin names, creating it from an automatic cluster's
    /// current members first. For settings kept per group outside the store,
    /// which need an identity an automatic cluster does not have.
    func userGroupID(for origin: MenuBarItemGroupOrigin, members: [MenuBarItem]) -> UUID? {
        switch origin {
        case let .user(id):
            return id
        case .automatic:
            var updated = groupSet
            guard let id = materialize(origin, members: members, in: &updated), commit(updated) else { return nil }
            return id
        }
    }

    /// Converts an automatic cluster into a user group over its current members
    /// and suppresses the bundle so both do not resolve at once.
    private func materialize(
        _ origin: MenuBarItemGroupOrigin,
        members: [MenuBarItem],
        in set: inout MenuBarItemGroupSet
    ) -> UUID? {
        guard case let .automatic(namespace) = origin else { return nil }
        let identifiers = members
            .filter { MenuBarItemGrouping.isGroupable($0.tag) }
            .map(\.uniqueIdentifier)
        guard let created = set.createGroup(name: nil, memberIdentifiers: identifiers) else {
            Self.diagLog.warning("cannot materialize automatic group \(namespace.description): too few members")
            return nil
        }
        set.suppressAutomatic(namespace)
        Self.diagLog.info("materialized automatic group \(namespace.description) into a user group")
        return created.id
    }

    // MARK: Profiles

    func snapshot() -> MenuBarItemGroupSet {
        groupSet
    }

    /// Only the group store can supply a snapshot to save over a profile's copy, and not a Set Aside's none (B1).
    var readableSnapshot: MenuBarItemGroupSet? {
        loadState == .unreadable || protection.isOn ? nil : groupSet
    }

    /// A profile's, a backup's or an import's groups. Exempt from the folder check: the profile names every item's section,
    /// so a folder it drops has nothing to put back (#300). With an unreadable group store, the snapshot still lands
    /// in memory for layout resolution and the saved copy stays available for recovery.
    func apply(_ set: MenuBarItemGroupSet?) {
        let before = groupSet
        commit(set ?? .empty, exempt: true)
        // A profile's groups, not an edit the user made: the next group-order pass doesn't start from the order Layout lists
        // (see takeProfileApplyFlag). Only when the groups changed, so a no-op apply leaves no flag to suppress a later edit.
        if groupSet != before { changesIncludeProfileApply = true }
    }

    /// An undo's or a redo's groups: an earlier set put back. Refused like any edit when it would drop a folder's group;
    /// undo routes it through the folders' restore first (LayoutEditUndo, UngroupUndo).
    func restore(_ set: MenuBarItemGroupSet) {
        guard protection.reinstates(restoring: set, over: groupSet) else {
            commit(set)
            return
        }
        // Back to the none a Set Aside left (an undo, or a folder edit taken back): so is its protection, marker first (S1).
        defaults?.set(true, forKey: GroupsSetAsideProtection.key)
        if commit(set) { protection.start(in: defaults) } else { defaults?.removeObject(forKey: GroupsSetAsideProtection.key) }
    }

    /// Whether a profile's groups were applied since the last time this was asked, which it clears. One debounced pass can hold
    /// a user's edit and a profile apply together; it counts as a profile apply.
    func takeProfileApplyFlag() -> Bool {
        defer { changesIncludeProfileApply = false }
        return changesIncludeProfileApply
    }
}

/// Set Aside (#460): the stored groups for its copy, and what follows it.
extension MenuBarItemGroupManager {
    /// The stored groups as they are, for a set-aside copy (GroupFolders+SetAside); nil when none are stored.
    var storedValueForSetAside: Any? { defaults?.object(forKey: storageKey) }

    /// Once the unreadable stored groups were copied aside: the groups in memory (a profile's applied this launch, or none,
    /// which protects profiles' groups) become the stored ones, and edits are saved again.
    func adoptAfterSetAside() {
        guard loadState == .unreadable else { return }
        loadState = groupSet == .empty ? .absent : .loaded
        if groupSet == .empty { protection.start(in: defaults) }
        savedByNewerVersion = false
        persist()
    }
}
