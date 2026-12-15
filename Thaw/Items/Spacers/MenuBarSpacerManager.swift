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

// MARK: - MenuBarSpacer

/// One user-created spacer item.
nonisolated struct MenuBarSpacer: Codable, Identifiable, Equatable {
    /// The narrowest useful spacer; anything below reads as a normal gap.
    static let minWidth: CGFloat = 8
    /// Wide enough to push items past a notch without being a footgun.
    static let maxWidth: CGFloat = 300
    /// A visible, obviously-intentional default gap.
    static let defaultWidth: CGFloat = 40

    let id: UUID
    var width: CGFloat
    /// Optional fill; nil renders the spacer as a fully transparent gap.
    var color: ThawColor?
    /// What it shows on the gap; nil, as in spacers saved before content existed, is a blank gap.
    var content: MenuBarSpacerContent?

    init(id: UUID = UUID(), width: CGFloat = Self.defaultWidth, color: ThawColor? = nil, content: MenuBarSpacerContent? = nil) {
        self.id = id
        self.width = width.clamped(to: Self.minWidth ... Self.maxWidth)
        self.color = color
        self.content = content?.normalized
    }
}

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

    /// Persisted in creation order; AppKit autosave owns user-arranged on-screen order.
    /// loadInitialState() is an ordinary method, so launch restore fires didSet and harmlessly rewrites loaded data.
    private(set) var spacers: [MenuBarSpacer] = [] {
        didSet {
            guard oldValue != spacers else { return }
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

    func performSetup() {
        loadInitialState()
        reconcileStatusItems()
    }

    private func loadInitialState() {
        guard let data = Defaults.data(forKey: .menuBarSpacers) else {
            return
        }
        do {
            spacers = try decoder.decode([MenuBarSpacer].self, from: data)
        } catch {
            diagLog.error("Error decoding spacers: \(error)")
        }
    }

    // MARK: Mutations

    func addSpacer() {
        spacers.append(MenuBarSpacer())
        reconcileStatusItems()
    }

    func removeSpacer(id: UUID) {
        spacers.removeAll { $0.id == id }
        reconcileStatusItems()
    }

    /// Adds a spacer with an undo that removes it, whose own undo puts it back.
    func addSpacer(undoManager: UndoManager?) {
        let added = MenuBarSpacer()
        spacers.append(added)
        reconcileStatusItems()
        // Weak, since the undo manager keeps this closure: a strong capture would keep it alive for good.
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in $0.removeSpacer(id: added.id, undoManager: undoManager) }
        undoManager?.setActionName(Self.addActionName)
    }

    /// Removes the spacer with an undo that puts it back in the same slot, with the same width and colour.
    func removeSpacer(id: UUID, undoManager: UndoManager?) {
        guard let index = spacers.firstIndex(where: { $0.id == id }) else { return }
        let removed = spacers[index]
        // Removal clears the saved slot, so undo writes it back before the spacer returns.
        let name = Self.autosaveName(for: id)
        let position: CGFloat? = ControlItemDefaults[.preferredPosition, name]
        removeSpacer(id: id)
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] manager in
            if let position {
                ControlItemDefaults[.preferredPosition, name] = position
            }
            manager.spacers.insert(removed, at: min(index, manager.spacers.count))
            manager.reconcileStatusItems()
            undoManager?.registerUndo(withTarget: manager) { $0.removeSpacer(id: removed.id, undoManager: undoManager) }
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
        guard let index = spacers.firstIndex(where: { $0.id == id }) else {
            return
        }
        spacers[index].width = width.clamped(to: MenuBarSpacer.minWidth ... MenuBarSpacer.maxWidth)
        reconcileStatusItems()
    }

    func setColor(_ cgColor: CGColor?, for id: UUID) {
        guard let index = spacers.firstIndex(where: { $0.id == id }) else {
            return
        }
        spacers[index].color = cgColor.map { ThawColor(cgColor: $0) }
        reconcileStatusItems()
    }

    nonisolated static var contentActionName: String {
        String(localized: "Change Spacer Content", comment: "Undo menu action name for changing what a menu bar spacer shows")
    }

    /// Sets what the spacer shows (nil: a blank gap), with an undo that puts the old content back.
    func setContent(_ content: MenuBarSpacerContent?, for id: UUID, undoManager: UndoManager?) {
        guard let index = spacers.firstIndex(where: { $0.id == id }) else { return }
        let old = spacers[index].content
        let new = content?.normalized
        guard old != new else { return }
        spacers[index].content = new
        reconcileStatusItems()
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in $0.setContent(old, for: id, undoManager: undoManager) }
        undoManager?.setActionName(Self.contentActionName)
    }

    // MARK: Status Items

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
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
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

    private func reconcileStatusItems() {
        // Drop items whose spacer is gone, and clean up the autosave litter
        // so removed spacers can't influence future layout.
        let wanted = Set(spacers.map(\.id))
        for (id, item) in statusItems where !wanted.contains(id) {
            OwnStatusBar.remove(item)
            statusItems[id] = nil
            applied[id] = nil
            let name = Self.autosaveName(for: id)
            ControlItemDefaults[.preferredPosition, name] = nil
            Defaults.store.removeObject(forKey: "NSStatusItem Visible \(name)")
            Defaults.store.removeObject(forKey: "NSStatusItem VisibleCC \(name)")
            diagLog.info("Removed spacer \(id)")
        }

        // Thaw isn't relaunched when the menu bar spacing changes, so an item can carry an old padding.
        let padding = OwnStatusItemSpacing.padding
        for spacer in spacers {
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

// MARK: - A Spacer's Tile

extension MenuBarSpacerManager {
    /// The spacer an item is, for its tile's menu (GRP-010), or nil: by its tag alone, Rebrab's own spacer autosave name
    /// with the id of a spacer still here. Any other tag is no spacer: another app's, a control's, a folder's, a removed
    /// spacer's, and Rebrab's own untitled tile (`Item-N`) before the spacer's window title lands. Layout's tiles carry
    /// synthetic window IDs, so a window can't say which spacer an untitled tile is; it stays editable in Layout › Spacers.
    func spacerID(for item: MenuBarItem) -> UUID? {
        let tag = item.tag
        guard tag.isThawOwnedNamespace, Self.isSpacerTag(tag),
              let id = UUID(uuidString: String(tag.title.dropFirst(Self.autosavePrefix.count))),
              spacers.contains(where: { $0.id == id })
        else { return nil }
        return id
    }
}
