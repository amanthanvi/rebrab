//
//  MenuBarSpacerManager.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import Combine
import MenuBarModel
import ThawUI

// MARK: - MenuBarSpacerManager

/// User-positioned gap status items support command-drag and layout-editor moves.
/// macOS 27 requires both NSStatusItem visibility defaults and a real button image for compositing.
@MainActor
@Observable
final class MenuBarSpacerManager {
    static nonisolated let autosavePrefix = MenuBarSpacerIdentity.autosavePrefix

    /// The existing title policy for display and order anchors.
    static nonisolated func isSpacerTag(_ tag: MenuBarItemTag) -> Bool {
        tag.title.hasPrefix(autosavePrefix)
    }

    /// Match by window while delayed button-window titles leave cached tags as generic "Item-0".
    func ownsWindowID(_ windowID: CGWindowID) -> Bool {
        spacerID(owningWindowID: windowID) != nil
    }

    func spacerID(owningWindowID windowID: CGWindowID) -> UUID? {
        statusItems.first { $0.value.button?.window?.windowServerID == windowID }?.key
    }

    private let diagLog = DiagLog(category: "MenuBarSpacerManager")
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// Descriptors are in creation order. The section controller owns placement.
    @ObservationIgnored weak var controller: (any MenuBarSectionControlling)?
    @ObservationIgnored weak var itemManager: MenuBarItemManager?
    @ObservationIgnored private var observers = Set<AnyCancellable>()
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var changingProfile = false
    private(set) var unreadable = false
    private(set) var spacers: [MenuBarSpacer] = [] {
        didSet {
            guard !loading, oldValue != spacers else { return }
            do {
                let data = try encoder.encode(spacers)
                Defaults.set(data, forKey: .menuBarSpacers)
                lastPersistenceFailure = nil
            } catch {
                diagLog.error("Error encoding spacers: \(error)")
                lastPersistenceFailure = error.localizedDescription
            }
        }
    }

    /// Exposes didSet write failures to the Layout pane because didSet cannot throw.
    /// Otherwise a visible but unsaved spacer would silently disappear on relaunch; nil means storage is current.
    private(set) var lastPersistenceFailure: String?

    /// The spacer whose width drag already has an undo step, and when it last moved.
    /// The undo manager is kept by identity only, so this does not keep it alive.
    @ObservationIgnored private var pendingWidthUndo: (id: UUID, undoManager: ObjectIdentifier, at: Date)?

    private var statusItems: [UUID: NSStatusItem] = [:]
    /// The spacer state and spacing padding each live status item was last configured with.
    private var applied: [UUID: (spacer: MenuBarSpacer, padding: CGFloat)] = [:]

    var displayedIDs: Set<UUID> { Set(statusItems.keys) }

    func performSetup(controller: (any MenuBarSectionControlling)? = nil, itemManager: MenuBarItemManager? = nil) {
        observers.removeAll()
        self.controller = controller
        self.itemManager = itemManager
        loadInitialState()
        reconcileStatusItems()
        guard let controller else { return }
        if let gate = itemManager?.appState?.menuBarManager.revealGate {
            let watch = Task { @MainActor [weak self] in
                for await _ in Observations({ gate.screeningRevision }).dropFirst() {
                    self?.reconcileStatusItems()
                }
            }
            AnyCancellable { watch.cancel() }.store(in: &observers)
        }
        controller.layoutChanges.merge(with: controller.revealedSectionChanges.map { _ in () })
            .sink { [weak self] in self?.reconcileStatusItems() }
            .store(in: &observers)
    }

    private func loadInitialState() {
        loading = true
        defer { loading = false }
        do {
            let raw = Defaults.object(forKey: .menuBarSpacers)
            guard raw == nil || raw is Data else { throw CocoaError(.coderReadCorrupt) }
            let data = raw as? Data
            let decoded = try data.map { try decoder.decode([MenuBarSpacer].self, from: $0) } ?? []
            guard Set(decoded.map(\.id)).count == decoded.count else { throw CocoaError(.coderReadCorrupt) }
            spacers = decoded
            unreadable = false
            lastPersistenceFailure = nil
        } catch {
            unreadable = true
            lastPersistenceFailure = String(localized: "Rebrab couldn’t read your saved spacers. Their data has been kept.")
            diagLog.error("Could not load spacer descriptors")
        }
    }

    /// Suppress the old descriptors during the synchronous membership change. Otherwise an outgoing spacer
    /// that the next profile omits could appear briefly in Visible before it is removed.
    func committingSpacers<Result>(_ next: [MenuBarSpacer]?, _ commit: () -> Result) -> Result {
        guard let next else { return commit() }
        changingProfile = true
        let result = commit()
        changingProfile = false
        replaceSpacers(next)
        return result
    }

    /// Replaces descriptors at the commit of an admitted profile or backup.
    @discardableResult
    func replaceSpacers(_ next: [MenuBarSpacer]) -> Bool {
        guard canEdit, Set(next.map(\.id)).count == next.count, (try? encoder.encode(next)) != nil else { return false }
        let removed = Set(spacers.map(\.id)).subtracting(next.map(\.id))
        pendingWidthUndo = nil
        spacers = next
        reconcileStatusItems()
        for id in removed { clearSlot(id) }
        return true
    }

    var canEdit: Bool { !unreadable && (controller as? RebrabSectionController)?.isLayoutHeld != true }

    // MARK: Mutations

    @discardableResult
    func addSpacer(undoManager: UndoManager? = nil) -> MenuBarSpacer? {
        let order = controller?.sectionItemOrder[.visible] ?? []
        return addSpacer(in: .visible, at: order.count, order: order, undoManager: undoManager)
    }

    @discardableResult
    func addSpacer(in section: MenuBarSectionName, at index: Int, order: [String], undoManager: UndoManager?) -> MenuBarSpacer? {
        guard canEdit, controller != nil || section == .visible else { return nil }
        let added = MenuBarSpacer()
        var ordered = order
        ordered.insert(added.identifier, at: index.clamped(to: 0 ... order.count))
        guard insert(added, section: section, order: ordered) else { return nil }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in $0.removeSpacer(id: added.id, undoManager: undoManager) }
        undoManager?.setActionName(Self.addActionName)
        return added
    }

    private func insert(_ added: MenuBarSpacer, section: MenuBarSectionName, order: [String]) -> Bool {
        guard let controller else {
            spacers.append(added)
            reconcileStatusItems()
            return true
        }
        return ExplicitLayoutEdit.perform {
            guard controller.setSection(section, identifier: added.identifier) else { return false }
            spacers.append(added)
            controller.setSectionOrder(order, for: section)
            reconcileStatusItems()
            EditScope.carrying([added.identifier]) { itemManager?.scheduleSectionOrderApply(for: section) }
            return true
        }
    }

    /// Removal forgets this descriptor and its own section slots. Undo leaves other items' edits intact.
    func removeSpacer(id: UUID, undoManager: UndoManager? = nil) {
        guard canEdit, let index = spacers.firstIndex(where: { $0.id == id }) else { return }
        let removed = spacers[index]
        let name = Self.autosaveName(for: id)
        let position: CGFloat? = ControlItemDefaults[.preferredPosition, name]
        spacers.remove(at: index)
        let slot = (controller as? RebrabSectionController)?.removeSpacerSlot(removed.identifier)
        reconcileStatusItems()
        clearSlot(id)
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] manager in
            guard manager.canEdit, !manager.spacers.contains(where: { $0.id == id }) else { return }
            if let position { ControlItemDefaults[.preferredPosition, name] = position }
            if let slot { (manager.controller as? RebrabSectionController)?.restoreSpacerSlot(slot) }
            manager.spacers.insert(removed, at: min(index, manager.spacers.count))
            manager.reconcileStatusItems()
            if let slot { ExplicitLayoutEdit.perform { manager.itemManager?.scheduleSectionOrderApply(for: slot.section) } }
            undoManager?.registerUndo(withTarget: manager) { [weak undoManager] in $0.removeSpacer(id: removed.id, undoManager: undoManager) }
            undoManager?.setActionName(Self.removeActionName)
        }
        undoManager?.setActionName(Self.removeActionName)
    }

    nonisolated static var removeActionName: String {
        String(localized: "Remove Spacer", comment: "Undo menu action name for removing a menu bar spacer")
    }

    nonisolated static var addActionName: String {
        String(localized: "Add Spacer", comment: "Undo menu action name for adding a menu bar spacer")
    }

    nonisolated static var widthActionName: String {
        String(localized: "Change Spacer Width", comment: "Undo menu action name for resizing a menu bar spacer")
    }

    /// Sets the width with one undo step per drag: a slider sends a change per tick,
    /// so steps for the same spacer within a second fold into the first one's undo.
    func setWidth(_ width: CGFloat, for id: UUID, undoManager: UndoManager?) {
        guard let old = spacers.first(where: { $0.id == id })?.width else { return }
        setWidth(width, for: id)
        guard let undoManager, old != spacers.first(where: { $0.id == id })?.width else { return }
        if let pending = pendingWidthUndo, pending.id == id, pending.undoManager == ObjectIdentifier(undoManager),
           Date.now.timeIntervalSince(pending.at) < 1
        {
            pendingWidthUndo?.at = .now
            return
        }
        pendingWidthUndo = (id, ObjectIdentifier(undoManager), .now)
        registerWidthUndo(restoring: old, for: id, undoManager: undoManager)
    }

    private func registerWidthUndo(restoring width: CGFloat, for id: UUID, undoManager: UndoManager) {
        undoManager.registerUndo(withTarget: self) { [weak undoManager] manager in
            guard let undoManager, let current = manager.spacers.first(where: { $0.id == id })?.width else { return }
            manager.pendingWidthUndo = nil
            manager.setWidth(width, for: id)
            manager.registerWidthUndo(restoring: current, for: id, undoManager: undoManager)
        }
        undoManager.setActionName(Self.widthActionName)
    }

    func setWidth(_ width: CGFloat, for id: UUID) {
        guard canEdit, width.isFinite, let index = spacers.firstIndex(where: { $0.id == id }) else { return }
        spacers[index].width = width.clamped(to: MenuBarSpacer.minWidth ... MenuBarSpacer.maxWidth)
        reconcileStatusItems()
    }

    func setColor(_ cgColor: CGColor?, for id: UUID, undoManager: UndoManager? = nil) {
        guard canEdit, let index = spacers.firstIndex(where: { $0.id == id }) else { return }
        let previous = spacers[index].color
        let color = cgColor.map { ThawColor(cgColor: $0) }
        guard color != previous else { return }
        spacers[index].color = color
        reconcileStatusItems()
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in $0.setColor(previous?.cgColor, for: id, undoManager: undoManager) }
        undoManager?.setActionName(String(localized: "Change Spacer Color"))
    }

    nonisolated static var contentActionName: String {
        String(localized: "Change Spacer Content", comment: "Undo menu action name for changing what a menu bar spacer shows")
    }

    /// Sets what the spacer shows (nil: a blank gap), with an undo that puts the old content back.
    func setContent(_ content: MenuBarSpacerContent?, for id: UUID, undoManager: UndoManager?) {
        guard canEdit, let index = spacers.firstIndex(where: { $0.id == id }) else { return }
        let old = spacers[index].content
        let new = content?.normalized
        guard old != new else { return }
        spacers[index].content = new
        reconcileStatusItems()
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in $0.setContent(old, for: id, undoManager: undoManager) }
        undoManager?.setActionName(Self.contentActionName)
    }
}

// MARK: - Status items

extension MenuBarSpacerManager {
    private static func autosaveName(for id: UUID) -> String {
        autosavePrefix + id.uuidString
    }

    /// The spacer's width on the bar: its own, or wider when its content needs it, never past the maximum.
    static func displayWidth(of spacer: MenuBarSpacer) -> CGFloat {
        min(max(spacer.width, spacer.content?.minimumWidth ?? 0), MenuBarSpacer.maxWidth)
    }

    /// macOS 27 requires a real image even for transparent gaps; contentless buttons are not composited. Content on
    /// no fill is a template, so the bar tints it as it does every other item; on a fill it takes black or white,
    /// whichever reads. Text with an emoji is no template, so the emoji keeps its colours; its other glyphs draw in the
    /// label colour, which resolves for the bar's appearance as the image is drawn.
    static func spacerImage(for spacer: MenuBarSpacer) -> NSImage {
        let fill = spacer.color.flatMap { NSColor(cgColor: $0.cgColor) }.flatMap { $0.alphaComponent > 0.01 ? $0 : nil }
        let content = spacer.content
        let keepsColors = content?.keepsColors ?? false
        let image = NSImage(size: NSSize(width: displayWidth(of: spacer), height: 18), flipped: false) { rect in
            if let fill {
                fill.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 2), xRadius: 4, yRadius: 4).fill()
            }
            content?.draw(in: rect, color: fill?.contrastingInk ?? (keepsColors ? .labelColor : .black))
            return true
        }
        image.isTemplate = fill == nil && content != nil && !keepsColors
        return image
    }

    private func assertWindowTitle(for id: UUID, attempt: Int) {
        guard let item = statusItems[id] else {
            return
        }
        let name = Self.autosaveName(for: id)
        if let window = item.button?.window {
            window.title = name
        } else if attempt < 20 {
            Task { @MainActor [weak self, weak item] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let item, self?.statusItems[id] === item else { return }
                self?.assertWindowTitle(for: id, attempt: attempt + 1)
            }
        } else {
            diagLog.warning("Spacer \(id) never produced a button window; title not set")
        }
    }

    /// Redraws the image only when the spacer changed, and resizes it when the spacer or the padding did.
    private func refresh(_ item: NSStatusItem, for spacer: MenuBarSpacer, padding: CGFloat) {
        let last = applied[spacer.id]
        if last?.spacer != spacer {
            item.button?.image = Self.spacerImage(for: spacer)
        }
        if last?.spacer != spacer || last?.padding != padding {
            item.length = OwnStatusItemSpacing.padded(length: Self.displayWidth(of: spacer), by: padding)
        }
        applied[spacer.id] = (spacer, padding)
    }

    private func clearSlot(_ id: UUID) {
        let name = Self.autosaveName(for: id)
        ControlItemDefaults[.preferredPosition, name] = nil
        Defaults.store.removeObject(forKey: "NSStatusItem Visible \(name)")
        Defaults.store.removeObject(forKey: "NSStatusItem VisibleCC \(name)")
    }

    func reconcileStatusItems() {
        guard !changingProfile else { return }
        let shown = displayedSpacers()
        let wanted = Set(shown.map(\.id))
        for (id, item) in statusItems where !wanted.contains(id) {
            let name = Self.autosaveName(for: id)
            // AppKit can discard a preferred position when an item is unregistered.
            let position: CGFloat? = ControlItemDefaults[.preferredPosition, name]
            OwnStatusBar.remove(item)
            if let position { ControlItemDefaults[.preferredPosition, name] = position }
            statusItems[id] = nil
            applied[id] = nil
        }

        let padding = OwnStatusItemSpacing.padding
        for spacer in shown {
            if let item = statusItems[spacer.id] {
                refresh(item, for: spacer, padding: padding)
                continue
            }

            let name = Self.autosaveName(for: spacer.id)
            // Migrate any state saved under the legacy control-item prefix.
            let legacyName = MenuBarSpacerIdentity.legacyAutosavePrefix + spacer.id.uuidString
            if ControlItemDefaults[.preferredPosition, name] == nil,
               let legacyPosition: CGFloat = ControlItemDefaults[.preferredPosition, legacyName]
            {
                ControlItemDefaults[.preferredPosition, name] = legacyPosition
                ControlItemDefaults[.preferredPosition, legacyName] = nil
            }
            Defaults.store.removeObject(forKey: "NSStatusItem Visible \(legacyName)")
            Defaults.store.removeObject(forKey: "NSStatusItem VisibleCC \(legacyName)")

            // Seed right of the Thaw icon to avoid concealed slots; assert both visibility channels before macOS 27 creation.
            if ControlItemDefaults[.preferredPosition, name] == nil {
                let thawIconPosition: CGFloat =
                    ControlItemDefaults[.preferredPosition, ControlItem.Identifier.visible.rawValue] ?? 0
                ControlItemDefaults[.preferredPosition, name] = max(thawIconPosition - 1, 0)
            }
            Defaults.store.set(true, forKey: "NSStatusItem Visible \(name)")
            Defaults.store.set(true, forKey: "NSStatusItem VisibleCC \(name)")

            let item = OwnStatusBar.statusItem(withLength: OwnStatusItemSpacing.padded(length: Self.displayWidth(of: spacer), by: padding))
            item.autosaveName = name
            item.button?.image = Self.spacerImage(for: spacer)
            item.button?.imageScaling = .scaleNone
            item.button?.toolTip = String(localized: "\(Constants.displayName) spacer")
            // Set AX identity so preferred-position moves can verify the spacer instead of a generic "Item-0".
            item.button?.setAccessibilityIdentifier(name)
            statusItems[spacer.id] = item
            // Retry delayed button-window creation; its title prevents generic "Item-0" cache identities.
            assertWindowTitle(for: spacer.id, attempt: 0)
            applied[spacer.id] = (spacer, padding)
            diagLog.info("Created spacer \(spacer.id), width=\(Int(spacer.width))pt")
        }
    }
}
