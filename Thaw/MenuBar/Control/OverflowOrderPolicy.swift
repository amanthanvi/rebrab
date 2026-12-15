//
//  OverflowOrderPolicy.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

/// The items the explicit edit running now moved, by canonical identifier (ADR 0014, M1 notes). Carried by
/// the edit's task and by the work it starts (a Task inherits it), so the order writes an edit leads to know
/// what the user moved. Empty outside an edit: an automatic pass moves nothing out of macOS's overflow.
nonisolated enum EditScope {
    @TaskLocal static var moved: Set<String> = []

    /// Runs body with moved added to the edit's moved items.
    static func carrying<Result>(_ moved: Set<String>, _ body: () throws -> Result) rethrows -> Result {
        try $moved.withValue(self.moved.union(moved), operation: body)
    }
}

/// Which items an order write may move while macOS collapses some into its
/// overflow (ADR 0014, M1 notes). The one place the rule lives.
///
/// The overflow stacks its items, so their order on the bar is unknown. An
/// automatic or whole-section apply (the Layout-order apply, the launch
/// re-lay, respacing, tie-breaks) leaves every item in it where it is. An item
/// the user moved in an explicit edit is written wherever it is, so it can come
/// out from behind the notch. What the edit moved travels with it (EditScope).
/// Every write that orders items goes through MechanismPositionStore, which asks here.
@MainActor
enum OverflowOrderPolicy {
    /// Whether a write may move the item with this identifier.
    nonisolated static func mayWrite(
        _ identifier: String,
        isInOverflow: Bool,
        isExplicitEdit: Bool,
        editMoved: Set<String>
    ) -> Bool {
        guard isInOverflow else { return true }
        return isExplicitEdit && editMoved.contains(MenuBarItemTag.canonicalPersistentIdentifier(identifier))
    }

    /// The live answer: an explicit edit is one ExplicitLayoutEdit marks, and its items are its EditScope's.
    static func mayWrite(_ item: MenuBarItem, isInOverflow: Bool) -> Bool {
        mayWrite(item.uniqueIdentifier, isInOverflow: isInOverflow, isExplicitEdit: ExplicitLayoutEdit.isActive, editMoved: EditScope.moved)
    }

    /// Whether a hidden item's place in an order can be trusted. A hidden item is one the bar doesn't draw
    /// (concealed in a section, or an app outside /Applications while anything is hidden), so Layout lists it at
    /// its retained snapshot's place, a guess next to drawn items. A profile's order says where it goes, and an
    /// item the user moved is where the user put it; any other hidden item's place is the guess.
    nonisolated static func isHiddenPlaceKnown(_ identifier: String, isProfileEdit: Bool, editMoved: Set<String>) -> Bool {
        isProfileEdit || editMoved.contains(MenuBarItemTag.canonicalPersistentIdentifier(identifier))
    }

    /// Whether a write may move a hidden item: an explicit edit only one whose place is known (a profile switch
    /// re-establishes every hidden item's order). An automatic pass plans only Rebrab's own items, which the bar draws.
    /// Under drift correction an item the bar doesn't draw is never written: its place is a guess, and leaving it
    /// fixed keeps the keys around it in the plan's guard.
    nonisolated static func mayWriteHidden(
        _ identifier: String,
        isExplicitEdit: Bool,
        isProfileEdit: Bool,
        editMoved: Set<String>,
        drift: DriftCorrectionScope.Scope? = DriftCorrectionScope.live
    ) -> Bool {
        guard drift == nil else { return false }
        return !isExplicitEdit || isHiddenPlaceKnown(identifier, isProfileEdit: isProfileEdit, editMoved: editMoved)
    }

    /// Whether the edit running now moved item (EditScope).
    static func isMoved(_ item: MenuBarItem) -> Bool {
        EditScope.moved.contains(MenuBarItemTag.canonicalPersistentIdentifier(item.uniqueIdentifier))
    }

    static func isHiddenPlaceKnown(_ item: MenuBarItem) -> Bool {
        isHiddenPlaceKnown(item.uniqueIdentifier, isProfileEdit: ProfileOrderScope.apple != nil, editMoved: EditScope.moved)
    }

    static func mayWriteHidden(_ item: MenuBarItem) -> Bool {
        mayWriteHidden(
            item.uniqueIdentifier,
            isExplicitEdit: ExplicitLayoutEdit.isActive,
            isProfileEdit: ProfileOrderScope.apple != nil,
            editMoved: EditScope.moved
        )
    }

    /// Commits a Layout edit's order for section, the one way every Layout commit goes, and runs it, and then
    /// (the apply it schedules), as the user's edit (ExplicitLayoutEdit) carrying what it moved (EditScope).
    ///
    /// What it moved is what the caller names: the item or group the user dragged or stepped, an undo's item,
    /// plus the items it brought into the section. Only where a caller can't name them (a sort) is it read from
    /// the pane's order before and after the edit, never from the record, whose order for overflowed items is
    /// only what was observed.
    ///
    /// - Parameters:
    ///   - moved: The items the user moved; nil to read them from the pane's orders.
    ///   - previous: The pane's order before the edit; nil for a drop that only added items, whose other items
    ///     kept their order.
    static func commitPaneOrder(
        _ order: [MenuBarItem],
        moved explicit: [MenuBarItem]? = nil,
        previous: [MenuBarItem]?,
        reassigned: [MenuBarItem] = [],
        section: MenuBarSectionName,
        controller: (any MenuBarSectionControlling)?,
        then: () -> Void = {}
    ) {
        let moved = editMoved(
            explicit: explicit.map(canonical),
            previous: previous.map(canonical),
            order: canonical(order),
            reassigned: canonical(reassigned),
            concealed: isConcealed(section, revealed: controller?.revealedSection)
        )
        SwapController.noteLayoutCommit(moved: moved)
        ExplicitLayoutEdit.perform {
            EditScope.carrying(moved) {
                controller?.setSectionOrder(from: order, for: section)
                then()
            }
        }
    }

    /// Whether section is concealed when an edit commits: not Visible, and not drawn by a reveal (revealing Always
    /// Hidden draws Hidden too). A revealed section's items can sit in macOS's overflow, so its edits keep
    /// Visible's rule for what moved.
    nonisolated static func isConcealed(_ section: MenuBarSectionName, revealed: MenuBarSectionName?) -> Bool {
        guard section != .visible else { return false }
        return revealed != section && !(section == .hidden && revealed == .alwaysHidden)
    }

    /// The items a Layout edit moved: the ones its caller names, or else those the pane's orders moved; with
    /// the items it reassigned either way.
    nonisolated static func editMoved(
        explicit: [String]?,
        previous: [String]?,
        order: [String],
        reassigned: [String],
        concealed: Bool = false
    ) -> Set<String> {
        guard let explicit else { return paneMoved(previous: previous, order: order, reassigned: reassigned, concealed: concealed) }
        return Set(explicit).union(reassigned)
    }

    /// The items a pane edit moved, read from its orders, and those it reassigned. Without a previous order,
    /// the order less the reassigned items stands for it.
    ///
    /// In Visible, those no longest common subsequence of the orders before and after keeps (moved(from:to:)):
    /// an item that traded places with a neighbour counts as unmoved, so an overflowed one stays behind the
    /// notch. A concealed section has no overflowed items, and its unmoved items are fixed (a hidden item is
    /// written only when moved), so there everything outside one longest common subsequence counts as moved,
    /// and a sort lands.
    nonisolated static func paneMoved(previous: [String]?, order: [String], reassigned: [String], concealed: Bool = false) -> Set<String> {
        let reassignedSet = Set(reassigned)
        let before = previous ?? order.filter { !reassignedSet.contains($0) }
        let moved = concealed ? outsideOneSubsequence(from: before, to: order) : moved(from: before, to: order)
        return moved.union(reassignedSet)
    }

    /// The identifiers in both orders outside one longest common subsequence of them.
    nonisolated static func outsideOneSubsequence(from old: [String], to new: [String]) -> Set<String> {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        let n = old.count, m = new.count
        var suffix = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                suffix[i][j] = old[i] == new[j] ? suffix[i + 1][j + 1] + 1 : max(suffix[i + 1][j], suffix[i][j + 1])
            }
        }
        var kept = Set<String>()
        var i = 0, j = 0
        while i < n, j < m {
            if old[i] == new[j] {
                kept.insert(old[i])
                i += 1
                j += 1
            } else if suffix[i + 1][j] >= suffix[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return Set(new).intersection(old).subtracting(kept)
    }

    /// What an edit of the record moved, for edits without a pane order (a profile switch): the items whose
    /// section changed, and in each section those outside a longest common subsequence of the order before
    /// and after.
    nonisolated static func recordMoved(from old: SectionLayoutRecord, to new: SectionLayoutRecord) -> Set<String> {
        var moved = Set(new.assignment.filter { old.assignment[$0.key] != $0.value }.keys)
        for section in MenuBarSectionName.allCases {
            moved.formUnion(Self.moved(from: old.order[section] ?? [], to: new.order[section] ?? []))
        }
        return moved
    }

    nonisolated static func canonical(_ items: [MenuBarItem]) -> [String] {
        items.map { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) }
    }

    /// The identifiers an edit from old to new certainly moved: those in both that no longest common
    /// subsequence keeps. Where two longest subsequences differ (an item stepped one slot past its neighbour),
    /// both items stay unmoved: the orders alone can't tell which one the user moved, and naming the wrong one
    /// would let an overflowed neighbour out from behind the notch. A caller that knows says (commitPaneOrder).
    /// An item new to the order was not moved by this edit (a section change records it).
    nonisolated static func moved(from old: [String], to new: [String]) -> Set<String> {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        let n = old.count, m = new.count
        // prefix[i][j]: the longest common subsequence of old[..<i] and new[..<j]; suffix[i][j]: of old[i...], new[j...].
        var prefix = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 1 ... n {
            for j in 1 ... m {
                prefix[i][j] = old[i - 1] == new[j - 1] ? prefix[i - 1][j - 1] + 1 : max(prefix[i - 1][j], prefix[i][j - 1])
            }
        }
        var suffix = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                suffix[i][j] = old[i] == new[j] ? suffix[i + 1][j + 1] + 1 : max(suffix[i + 1][j], suffix[i][j + 1])
            }
        }
        let longest = prefix[n][m]
        let positions = Dictionary(new.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var keepable = Set<String>()
        for (i, identifier) in old.enumerated() {
            guard let j = positions[identifier] else { continue }
            // The pair (i, j) lies on some longest common subsequence.
            if prefix[i][j] + 1 + suffix[i + 1][j + 1] == longest { keepable.insert(identifier) }
        }
        return Set(new).intersection(old).subtracting(keepable)
    }
}

/// Who may write which order-table keys under Rebrab's controller (ADR 0014, M1 notes).
///
/// The user's and Apple's items are written only by an explicit Layout edit or
/// a profile switch, which is the user's choice too (and by Restore, which
/// writes through MenuBarController, not the store). A profile writes Apple's
/// items only when its order lists them (ProfileOrderScope). Every automatic
/// pass (arrival restore, reveal reconcile, deferred layout reconcile,
/// overflow rebalance, post-restriction repair, structural normalization,
/// tie-breaks, store hygiene) writes only Rebrab's own keys, and plans with only
/// Rebrab's own items (mayPlan). Drift correction writes exactly the keys of the
/// items that drifted (DriftCorrectionScope), never an overflowed or Apple item's, nor Rebrab's own (MB-SEC-037). On macOS 27 hiding never touches the order table,
/// so an item that comes back lands at its table position by itself, and nothing
/// needs re-applying. MechanismPositionStore asks here before every write.
@MainActor
enum OrderWriteOrigin {
    private static let diagLog = DiagLog(category: "OrderWriteOrigin")

    /// Where MenuBarAgent keys this app's own items.
    static let ownLocation = MechanismPositionStore.ownLocation(
        bundleID: Bundle.main.bundleIdentifier,
        bundlePath: Bundle.main.bundlePath,
        executableName: Bundle.main.executableURL?.lastPathComponent
    )

    /// Whether a writer may write key: an explicit edit writes any (a profile switch an Apple-owned one only
    /// when its order lists it), an automatic pass only Rebrab's own.
    nonisolated static func mayWrite(
        _ key: String,
        isExplicit: Bool,
        ownLocation: String?,
        apple: AppleScope? = nil,
        drift: DriftCorrectionScope.Scope? = DriftCorrectionScope.live
    ) -> Bool {
        // Drift correction, an automatic pass, writes exactly the keys of the items that drifted: no other key of the
        // user's, and not Rebrab's own, whatever the write (MB-SEC-037, R3).
        if !isExplicit, let drift { return drift.keys.contains(key) }
        let parsed = ItemKey(key)
        if ownLocation != nil, parsed.location == ownLocation { return true }
        guard isExplicit else { return false }
        guard let apple, apple.owned.contains(key) || isAppleOwned(parsed) else { return true }
        return apple.listed.contains(key)
    }

    /// Apple's own items by key shape alone: MenuBarAgent's modules and status items keyed under a com.apple
    /// bundle identifier. An Apple item outside /Applications is keyed by its executable name, so a profile
    /// switch decides from the item itself (isAppleOwned(_: MenuBarItem)) and carries the keys.
    nonisolated static func isAppleOwned(_ key: ItemKey) -> Bool {
        key.isModule || key.location?.hasPrefix("com.apple.") == true
    }

    /// Whether item is Apple's: MenuBarAgent's own, or an app with a com.apple bundle identifier.
    nonisolated static func isAppleOwned(_ item: MenuBarItem) -> Bool {
        item.tag.namespace == .menuBarAgent || item.tag.namespace.bundleIdentifier?.hasPrefix("com.apple.") == true
    }

    /// Whether a pass may plan with item at all: an explicit edit with any, an automatic pass only with
    /// Rebrab's own, so it leaves the user's items out up front instead of planning moves the write refuses.
    nonisolated static func mayPlan(
        _ item: MenuBarItem,
        isExplicit: Bool,
        ownPID: pid_t,
        drift: DriftCorrectionScope.Scope? = DriftCorrectionScope.live
    ) -> Bool {
        // Under drift correction every item is planned, the ones outside its scope as fixed anchors: mayWrite leaves
        // their keys alone, so a plan that needs one moved is refused.
        isExplicit || (item.sourcePID ?? item.ownerPID) == ownPID || drift != nil
    }

    static func mayPlan(_ item: MenuBarItem) -> Bool {
        mayPlan(item, isExplicit: ExplicitLayoutEdit.isActive, ownPID: ProcessInfo.processInfo.processIdentifier)
    }

    /// The changes the current writer may make; an automatic pass leaves the rest alone.
    static func allowedChanges(_ changes: [PositionChange]) -> [PositionChange] {
        let isExplicit = ExplicitLayoutEdit.isActive
        let kept = changes.filter { change in
            mayWrite(change.key.rawValue, isExplicit: isExplicit, ownLocation: ownLocation, apple: ProfileOrderScope.apple)
        }
        let skippedCount = changes.count - kept.count
        if skippedCount > 0 {
            diagLog.debug("left \(skippedCount) key(s) alone: not this writer's to move")
        }
        return kept
    }

    /// Whether the writer running now may write key, the testing write scope and a swap's landing (only the arriving
    /// items' keys) included. Quiet: for planning, so a plan counts the keys it may not write as fixed and is refused
    /// rather than trimmed (MechanismPositionStore).
    static func mayWriteNow(_ key: ItemKey) -> Bool {
        mayWrite(key.rawValue, isExplicit: ExplicitLayoutEdit.isActive, ownLocation: ownLocation, apple: ProfileOrderScope.apple)
            && TestingWriteScope.allowsKey(key.rawValue, scope: TestingWriteScope.locations, ownLocation: ownLocation)
            && SwapWriteScope.allows(key.rawValue) && OrganizeWriteScope.allows(key.rawValue)
    }

    /// The keys of table the writer running now may not write.
    static func unwritableKeys(in table: PositionTable) -> Set<ItemKey> {
        Set(table.keys.filter { !mayWriteNow($0) })
    }

    /// The named keys the current writer may patch or remove.
    static func allowedKeys(_ keys: some Collection<String>) -> Set<String> {
        let isExplicit = ExplicitLayoutEdit.isActive
        let unique = Set(keys)
        let kept = unique.filter { key in
            mayWrite(key, isExplicit: isExplicit, ownLocation: ownLocation, apple: ProfileOrderScope.apple)
                && OrganizeWriteScope.allows(key)
        }
        let skippedCount = unique.count - kept.count
        if skippedCount > 0 {
            diagLog.debug("left \(skippedCount) key(s) alone: not this writer's to move")
        }
        return kept
    }
}

extension OverflowOrderPolicy {
    /// An order write's targets, what it waits for: what the user moved, or the whole order for a profile switch, whose
    /// order is the profile's (its moved set names only what the record changed), or when nothing is named. An order
    /// pairs every item in it, targets or not, from the edit's walk (SettledEdit, WalkedScope).
    static func editTargets(of ordered: [MenuBarItem]) -> [MenuBarItem] {
        let moved = ordered.filter(isMoved)
        return ProfileOrderScope.apple != nil || moved.isEmpty ? ordered : moved
    }
}

/// The Apple-owned items during a profile switch, by order-table key: every Apple-owned live item (decided from
/// the item: a com.apple bundle or MenuBarAgent's own, whatever its key's shape) and those the profile's order
/// lists. A profile that leaves Clock, Wi-Fi and the rest out of its order leaves them where they are.
struct AppleScope: Sendable, Equatable {
    var owned: Set<String>
    var listed: Set<String>

    func union(_ other: AppleScope) -> AppleScope {
        AppleScope(owned: owned.union(other.owned), listed: listed.union(other.listed))
    }
}

/// The Apple scope of the profile switch running now; nil outside one.
nonisolated enum ProfileOrderScope {
    @TaskLocal static var apple: AppleScope?
}
