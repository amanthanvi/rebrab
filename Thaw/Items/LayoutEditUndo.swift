//
//  LayoutEditUndo.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Undo for layout edits that aren't moves: grouping, folders, item names and icons.
/// Each registers a redo when undone, so redo always works.
@MainActor
enum LayoutEditUndo {
    /// A step's name, read at each registration, so a name made of a group's stays off steps registered while a reveal
    /// lock is on (shownName).
    typealias StepName = @MainActor () -> String

    /// Runs edit, then registers an undo that puts the groups back as they were.
    ///
    /// An edit that would drop a folder's group puts the folder's members back first, under one authorization
    /// (GroupFolders.dissolving, #300), so it can land later, or not at all: the undo is registered once it lands, and
    /// completion says whether it did.
    /// - Parameter taking: identifiers the edit takes out of their group without putting them in another, such as a
    ///   removed member, which stay where they are.
    /// - Parameter joining: the edit is an Add to, whose members start a new membership (#364). Its undo and redo pass
    ///   none: they put back a membership that continues.
    static func editGroups(
        _ actionName: @autoclosure @escaping StepName,
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager?,
        taking: Set<String> = [],
        joining: Bool = false,
        edit: @escaping GroupEdit,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        let before = manager.snapshot()
        manager.routing(edit, taking: taking, joining: joining) { outcome in
            guard case let .done(dissolved) = outcome else {
                completion?(false)
                return
            }
            let after = manager.snapshot()
            // An edit that changed nothing opens no group, unless a completion may register inside it (#346).
            grouped(undoManager, registering: after != before || completion != nil) {
                if let undoManager, after != before {
                    registerGroups(restoring: before, redoing: after, reinstating: dissolved, actionName: actionName, manager: manager, undoManager: undoManager)
                }
                completion?(true)
            }
        }
    }

    /// name, or nil while any reveal lock is on: an undo step keeps its title past a relock, so it names no group whose
    /// name may come from an item behind the lock (MB-SEC-056).
    static func shownName(_ name: String, appState: AppState?) -> String? {
        appState?.menuBarManager.revealGate.isAnyLockOn == true ? nil : name
    }

    /// Runs body inside an undo group when none is open, as when an edit lands after Touch ID, outside the event that
    /// asked for it: its registrations are then one step.
    ///
    /// An undo group with nothing in it is still a step: Undo enables and does nothing (#346). `registering` says whether
    /// body registers anything; a caller that knows it won't passes false, and body runs with no group.
    static func grouped(_ undoManager: UndoManager?, registering: Bool = true, _ body: () -> Void) {
        guard registering, let undoManager, undoManager.groupingLevel == 0, !undoManager.isUndoing, !undoManager.isRedoing else { return body() }
        undoManager.beginUndoGrouping()
        body()
        undoManager.endUndoGrouping()
    }

    /// The undo of a group edit that already landed outside editGroups (a folder transaction, GroupFolders+Transaction),
    /// as editGroups registers it: nothing when the groups didn't change.
    static func registerGroupEdit(
        _ actionName: @autoclosure @escaping StepName,
        restoring before: MenuBarItemGroupSet,
        reinstating dissolved: [GroupFolders.DissolvedFolder],
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager?
    ) {
        let after = manager.snapshot()
        guard let undoManager, after != before else { return }
        registerGroups(restoring: before, redoing: after, reinstating: dissolved, actionName: actionName, manager: manager, undoManager: undoManager)
    }

    /// The undo puts old back, and makes each folder the edit dissolved one again, with its members back in Hidden; a
    /// redo that drops a folder's group again puts its members back first (#300).
    private static func registerGroups(
        restoring old: MenuBarItemGroupSet,
        redoing new: MenuBarItemGroupSet,
        reinstating dissolved: [GroupFolders.DissolvedFolder],
        actionName: @escaping StepName,
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager
    ) {
        undoManager.registerUndo(withTarget: manager) { [weak undoManager] manager in
            undoGroups(restoring: old, redoing: new, reinstating: dissolved, actionName: actionName, manager: manager, undoManager: undoManager)
        }
        undoManager.setActionName(actionName())
    }

    /// Runs the undo registerGroups registers. The put-back can wait for Touch ID, so its inverse is registered now, while
    /// the manager is still undoing or redoing, and filled in once the put-back lands: registered then, it would be a new
    /// edit, and the redo would be lost (#353).
    private static func undoGroups(
        restoring old: MenuBarItemGroupSet,
        redoing new: MenuBarItemGroupSet,
        reinstating dissolved: [GroupFolders.DissolvedFolder],
        actionName: @escaping StepName,
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager?
    ) {
        let inverse = undoManager.map { DeferredInverse($0, actionName: actionName()) }
        manager.putBack(old, reinstating: dissolved) { [weak undoManager] outcome in
            guard case let .done(undone) = outcome else {
                inverse?.discard()
                return
            }
            inverse?.fill { [weak undoManager] in
                undoGroups(restoring: new, redoing: old, reinstating: undone, actionName: actionName, manager: manager, undoManager: undoManager)
            }
        }
    }

    /// Shows or stops showing a group as a folder; undo flips it back for every
    /// item it moved and restores the groups it changed.
    ///
    /// The undo is registered once the setting has changed, which for Folder off waits for a locked section's
    /// authorization. setFolder does nothing for a group it can't resolve, during a swap, or when the authorization is
    /// cancelled; then there's nothing to undo. A refused undo or redo is used up.
    ///
    /// An automatic group becomes a user group as its Folder on turns it on (#301), so the undo turns that user group's
    /// folder off, through the same restore as any folder, and then gives the automatic group back; its redo turns the
    /// automatic group's folder on again. `inverse` and `afterChange` carry that through the undo call: the origin the
    /// redo turns on, and the groups to put back once the folder is off.
    ///
    /// `actionName` names the step in place of "Folder Setting for <name>". The registration lands in the completion,
    /// which can be after Touch ID, so a caller that names its own step passes the name here: set on a group the caller
    /// opened around the call, it would name an empty one (#348).
    static func setFolder(
        _ isFolder: Bool,
        for origin: MenuBarItemGroupOrigin,
        members: [MenuBarItem],
        name: String,
        manager: MenuBarItemGroupManager,
        folders: GroupFolders,
        undoManager: UndoManager?,
        inverse: MenuBarItemGroupOrigin? = nil,
        afterChange: (@MainActor () -> Void)? = nil,
        actionName: String? = nil,
        inverseOf pending: DeferredInverse? = nil
    ) {
        guard folders.isFolder(origin) != isFolder else {
            pending?.discard()
            return
        }
        let before = manager.snapshot()
        folders.setFolder(
            isFolder,
            for: origin,
            members: members,
            completion: { [weak undoManager] moved, id, dissolved in
                let folder = MenuBarItemGroupOrigin.user(id)
                // A new folder takes in its members' app siblings, which undo takes out again.
                let changedGroups = manager.snapshot() != before
                afterChange?()
                guard folders.isFolder(folder) == isFolder else {
                    pending?.discard()
                    return
                }
                // The undo, which runs the inverse. The inverse can wait for Touch ID, so it is registered at the start of the
                // undo, as the redo, and filled in once it lands (#353).
                let undo = folderUndo(
                    undoing: isFolder,
                    origin: origin,
                    folder: folder,
                    inverse: inverse,
                    moved: moved,
                    dissolved: dissolved,
                    name: name,
                    manager: manager,
                    folders: folders,
                    before: before,
                    changedGroups: changedGroups,
                    undoManager: undoManager
                )
                if let pending {
                    // This is an undo's or a redo's inverse: it takes the place registered for it.
                    pending.fill(undo)
                    return
                }
                grouped(undoManager) {
                    undoManager?.registerUndo(withTarget: folders) { _ in undo() }
                    undoManager?.setActionName(actionName ?? folderStepName(name, appState: folders.appState))
                }
            },
            declined: { pending?.discard() }
        )
    }

    /// "Folder Setting for <name>", read at each registration: no name while a reveal lock is on (shownName).
    private static func folderStepName(_ name: String, appState: AppState?) -> String {
        shownName(name, appState: appState).map {
            String(localized: "Folder Setting for \($0)", comment: "Undo menu action name for showing a group as a folder or not")
        } ?? String(localized: "Folder Setting", comment: "Undo menu action name for showing a group as a folder or not, naming none")
    }

    /// The undo of a folder setting that just landed: it runs the inverse, which can wait for Touch ID, so the inverse is
    /// registered at the start of the undo, as the redo, and filled in once it lands (#353).
    private static func folderUndo(
        undoing isFolder: Bool,
        origin: MenuBarItemGroupOrigin,
        folder: MenuBarItemGroupOrigin,
        inverse: MenuBarItemGroupOrigin?,
        moved: [MenuBarItem],
        dissolved: [GroupFolders.DissolvedFolder],
        name: String,
        manager: MenuBarItemGroupManager,
        folders: GroupFolders,
        before: MenuBarItemGroupSet,
        changedGroups: Bool,
        undoManager: UndoManager?
    ) -> @MainActor () -> Void {
        { [weak undoManager] in
            let next = undoManager.map { DeferredInverse($0, actionName: folderStepName(name, appState: folders.appState)) }
            if let inverse {
                // The redo of an automatic group's Folder on: the automatic group is back, so it turns on again.
                setFolder(!isFolder, for: inverse, members: moved, name: name, manager: manager, folders: folders, undoManager: undoManager, inverseOf: next)
                return
            }
            // The groups Folder on changed (an automatic group made a user group, app siblings taken in) come back only
            // once the folder is off, which can wait for Touch ID: put back sooner, the folder's group would go while
            // it's still a folder (#300). The folders its edit dissolved come back with them when that lands at once;
            // otherwise as plain groups, so nothing waits after the Folder off (#360).
            var putBack: (@MainActor () -> Void)?
            if changedGroups {
                putBack = {
                    if folders.reinstatesAtOnce(dissolved, applying: before) {
                        manager.putBack(before, reinstating: dissolved) { _ in /* It landed at once: nothing waits on it. */ }
                    } else {
                        manager.routing({ groups in groups.restore(before) })
                    }
                }
            }
            setFolder(
                !isFolder,
                for: folder,
                members: moved,
                name: name,
                manager: manager,
                folders: folders,
                undoManager: undoManager,
                inverse: folder == origin ? nil : origin,
                afterChange: putBack,
                inverseOf: next
            )
        }
    }

    /// #309's Forget Missing Items: the app's untitled keys no item wears, forgotten as one undo step whose undo puts them
    /// back as they were and whose redo forgets them again. Nothing, and no step, once the controller no longer holds the app
    /// drifted. A redo `mayRedo` refuses (the app has an item behind a lock now, #501) changes nothing and is used up.
    static func forgetMissingUntitledItems(of bundleID: String, controller: RebrabSectionController, undoManager: UndoManager?, mayRedo: @escaping @MainActor () -> Bool = { true }) {
        let forgotten = controller.forgetMissingUntitledItems(of: bundleID)
        guard let undoManager, !forgotten.isEmpty else { return }
        grouped(undoManager) {
            registerForgotten(forgotten, controller: controller, undoManager: undoManager, mayRedo: mayRedo)
        }
    }

    private static func registerForgotten(_ forgotten: [SectionLayoutRecord.Forgotten], controller: RebrabSectionController, undoManager: UndoManager, mayRedo: @escaping @MainActor () -> Bool) {
        let actionName = String(localized: "Forget Missing Items", comment: "Undo menu action name for forgetting an app's unnamed items that no longer exist")
        undoManager.registerUndo(withTarget: controller) { [weak undoManager] controller in
            controller.restoreUntitledKeys(forgotten)
            undoManager?.registerUndo(withTarget: controller) { [weak undoManager] controller in
                guard mayRedo() else { return }
                let again = controller.forgetUntitledKeys(Set(forgotten.map(\.key)))
                guard let undoManager, !again.isEmpty else { return }
                registerForgotten(again, controller: controller, undoManager: undoManager, mayRedo: mayRedo)
            }
            undoManager?.setActionName(actionName)
        }
        undoManager.setActionName(actionName)
    }

    /// Renames an item; nil or empty restores the name its app gives it.
    static func rename(_ item: MenuBarItem, to name: String?, undoManager: UndoManager?) {
        let old = item.customName
        guard old != name else { return }
        var item = item
        item.customName = name
        undoManager?.registerUndo(withTarget: MenuBarItemIconChoices.shared) { [weak undoManager] _ in
            rename(item, to: old, undoManager: undoManager)
        }
        undoManager?.setActionName(String(localized: "Rename Item", comment: "Undo menu action name for renaming a menu bar item"))
    }

    /// A rename from a Layout host's editor or inspector: none for an item behind a lock for that host now, whose editor is
    /// going, so a draft typed before a relock or a move behind a lock is dropped, not saved (MB-SEC-056, 06#1).
    static func rename(_ item: MenuBarItem, to name: String?, in presentationID: UUID?, gate: RevealGate, undoManager: UndoManager?) {
        guard !gate.isScreened(item.uniqueIdentifier, for: presentationID) else { return }
        rename(item, to: name, undoManager: undoManager)
    }

    /// Sets or clears an item's chosen icon; undo restores the previous choice.
    static func setIcon(_ image: NSImage?, for item: MenuBarItem, undoManager: UndoManager?) {
        let choices = MenuBarItemIconChoices.shared
        let old = choices.hasChoice(for: item) ? choices.image(for: item) : nil
        choices.setImage(image, for: item)
        undoManager?.registerUndo(withTarget: choices) { [weak undoManager] _ in
            setIcon(old, for: item, undoManager: undoManager)
        }
        undoManager?.setActionName(String(localized: "Change Icon", comment: "Undo menu action name for choosing a menu bar item's icon"))
    }
}

/// The redo an undo registers for itself when the work it starts can finish after it returned (#353).
///
/// An undo or redo that waits for Touch ID finishes after NSUndoManager stopped undoing, so an inverse registered then
/// is a new edit: it lands on the undo stack and clears the redo stack. Registering the inverse while the manager is
/// still undoing makes it the redo, so this registers one at once and runs whatever `fill` is given once the work lands.
/// `discard` takes it back when the work won't happen (a cancel, a refusal), and a redo used before the work landed does
/// nothing and is used up.
///
/// Work that asks nothing (no reveal lock stands in its way when the undo runs) is filled at once instead, with the whole
/// inverse, as an undo registered before the work ran used to be: a Redo pressed before the work lands still runs it.
@MainActor
final class DeferredInverse {
    // The registered handler keeps the inverse alive while it is in the history.
    private weak var undoManager: UndoManager?
    private var step: (@MainActor () -> Void)?
    private var filledAtOnce = false

    /// Call while undoManager is undoing or redoing: registered at any other time, this is a new edit.
    init(_ undoManager: UndoManager, actionName: String) {
        self.undoManager = undoManager
        undoManager.registerUndo(withTarget: self) { [self] _ in step?() }
        undoManager.setActionName(actionName)
    }

    /// What the registered inverse runs, once the work it follows has landed.
    func fill(_ step: @escaping @MainActor () -> Void) {
        guard !filledAtOnce else { return }
        self.step = step
    }

    /// Fills the inverse now, when asksFirst is false, for work that waits on no answer; a later fill or discard then
    /// changes nothing. Returns whether it did.
    @discardableResult
    func fillAtOnce(unless asksFirst: Bool, _ step: @escaping @MainActor () -> Void) -> Bool {
        guard !asksFirst else { return false }
        self.step = step
        filledAtOnce = true
        return true
    }

    /// The work won't happen: the inverse isn't there to run.
    func discard() {
        guard !filledAtOnce else { return }
        undoManager?.removeAllActions(withTarget: self)
    }
}
