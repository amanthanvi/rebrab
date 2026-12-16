//
//  IslandFileDrop.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// One drag can cross from the tracking strip to the panel as it opens. Only the view
/// that currently owns the drag may deliver it, and only to the original running module.
@MainActor
final class IslandFileDrop {
    private weak var unit: IslandUnit?
    private weak var owner: NSView?
    private weak var target: (any NotchFileDropTarget)?
    private var sequence: Int?

    init(unit: IslandUnit) {
        self.unit = unit
    }

    func enter(_ info: NSDraggingInfo, in view: NSView) -> NSDragOperation {
        guard let unit, let page = activePage(in: unit, view: view),
              let offered = unit.offeredPages.first(where: { $0.id == page })?.fileDropTarget,
              sequence != info.draggingSequenceNumber || offered === target,
              accepts(info, target: offered), unit.drag(.entered) else { return [] }
        owner = view
        sequence = info.draggingSequenceNumber
        target = offered
        let operation = update(info, in: view)
        // A visibility change during the open can leave no page to receive the drop.
        // AppKit need not send an end for a refused entry.
        if operation.isEmpty { end(info) }
        return operation
    }

    /// AppKit asks repeatedly while the pointer rests. Use the drawn page here and
    /// re-read the live offer at drop time, without rebuilding every page on each update.
    func update(_ info: NSDraggingInfo, in view: NSView) -> NSDragOperation {
        guard let unit, owner === view, sequence == info.draggingSequenceNumber,
              unit.machine.isDragging, unit.machine.isOpen, let target,
              let page = activePage(in: unit, view: view), page == unit.model.selectedPage,
              unit.model.pages.first(where: { $0.id == page })?.fileDropTarget === target,
              accepts(info, target: target) else { return [] }
        return .copy
    }

    func prepare(_ info: NSDraggingInfo, in view: NSView) -> Bool {
        guard !update(info, in: view).isEmpty, let unit, let target else { return false }
        return unit.offeredPages.first { $0.id == unit.model.selectedPage }?.fileDropTarget === target
    }

    func perform(_ info: NSDraggingInfo, in view: NSView) -> Bool {
        guard prepare(info, in: view), let target else { return false }
        // Reading promised data may re-enter AppKit. Consume the offer before calling out.
        self.target = nil
        return target.perform(info)
    }

    func exit(_ info: NSDraggingInfo?, from view: NSView) {
        guard owner === view, info == nil || sequence == info?.draggingSequenceNumber else { return }
        owner = nil
        _ = unit?.drag(.exited)
    }

    func end(_ info: NSDraggingInfo) {
        guard sequence == info.draggingSequenceNumber else { return }
        target = nil
        owner = nil
        _ = unit?.drag(.ended)
    }

    /// A more specific target, such as AirDrop, took over inside the panel.
    func yieldToContent() {
        owner = nil
    }

    private func activePage(in unit: IslandUnit, view: NSView) -> ModuleID? {
        let controller = unit.controller
        guard view === unit.tracking.contentView || view === unit.panel?.hostingView,
              controller.units[unit.screen.displayID] === unit, controller.acceptsDrops(),
              !controller.isOpeningBlocked(), !unit.hasVisibleChildWindow else { return nil }
        return controller.content.dropPage()
    }

    private func accepts(_ info: NSDraggingInfo, target: any NotchFileDropTarget) -> Bool {
        info.draggingSource == nil && info.draggingSourceOperationMask.contains(.copy) && target.accepts(info)
    }
}
