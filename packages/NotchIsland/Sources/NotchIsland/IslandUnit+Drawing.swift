//
//  IslandUnit+Drawing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

extension IslandUnit {
    /// Draws what the current facts call for.
    func apply() {
        let facts = IslandFacts(
            visibility: visibility,
            isTrayOpen: machine.isOpen,
            pointerInside: pointerInside,
            hasCompactActivity: hasCompact,
            hasBanner: hasBanner,
            isPreviewing: machine.isPreviewing && machine.canPreview
        )
        let state = facts.state
        let body = bodyFrame(for: state)
        defer {
            // An ear that went takes its entry with it, so its return counts as a new entry.
            if leftEarRect == nil {
                pointerInLeftEar = false
            }
        }
        // The neck follows the lanes, so a lane ending while the tray is open narrows it.
        let neck = state == .expanded || state == .banner || state == .preview ? earsFrame : nil
        guard state != appliedState || body != appliedBody || neck != appliedNeck else {
            reportFirstShowContent(for: state)
            return
        }
        let wasOpen = appliedState == .expanded
        appliedState = state
        // The capsule's idle pill is the tracking window's; it draws whenever the Island isn't hidden.
        tracking.drawsPill = screen.isCapsule && state != .hidden
        appliedBody = body
        appliedNeck = neck
        if state == .expanded, !wasOpen {
            model.pages = offeredPages
            // A drag opens the tray on the page that takes its drop (NS-SHELF-002).
            // A module's own shortcut opens on its page (NS-SHELF-010).
            let preferred = requestedPage ?? (machine.isDragging ? controller.content.dropPage() : nil) ?? controller.content.defaultPage()
            model.selectedPage = model.pages.contains { $0.id == preferred } ? preferred : model.pages.first?.id
            bindPage(requested: requestedPage)
            requestedPage = nil
        } else if wasOpen, state != .expanded {
            invalidatePage()
        }
        render(state, body: body)
        controller.unitDidChangeState(self)
    }

    /// The pages this Island offers: only those its surface and display allow
    /// (`NotchTrayPage.isAvailable`), in their order.
    var offeredPages: [NotchTrayPage] {
        NotchTrayPage.available(
            controller.content.pages(),
            surface: screen.isCapsule ? .capsule : .notch,
            displayID: screen.displayID
        )
    }

    /// The notch, with an ear only on a side whose lane is live: the compact body, and the open
    /// body's width within the bar. The right ear is reserved (MB-OVF-010), so drawing it never
    /// covers an item; the left ear draws only while the settled menus leave room. The capsule
    /// grows its pill by an ear on each side while an activity is live, within its room.
    var earsFrame: CGRect {
        let metrics = screen.metrics
        let ear = max(0, controller.earWidth)
        if let room = screen.capsuleRoom {
            return hasCompact ? IslandGeometry.capsuleCompact(pill: metrics.notch, room: room, earWidth: ear) : metrics.notch
        }
        let left = model.leading != nil && leftEarFits
        let right = model.trailing == nil ? 0 : IslandGeometry.drawnRightEarWidth(
            metrics,
            earWidth: ear,
            firstItemMinX: controller.firstItemMinX(screen.screen)
        )
        let minX = metrics.notch.minX - (left ? ear : 0)
        let maxX = metrics.notch.maxX + right
        return CGRect(x: minX, y: metrics.notch.minY, width: maxX - minX, height: metrics.notch.height)
    }

    /// The body as the rects it covers: the body itself while compact; open, the neck through
    /// the whole bar, from the screen's top, and the body below the bar, never the bar band
    /// beside the neck.
    func pieces(body: CGRect, neck: CGRect?) -> [CGRect] {
        guard let neck else { return [body] }
        let barBottom = screen.metrics.screenFrame.maxY - screen.barHeight
        let neckPiece = CGRect(x: neck.minX, y: barBottom, width: neck.width, height: screen.barHeight)
        let below = CGRect(x: body.minX, y: body.minY, width: body.width, height: max(0, barBottom - body.minY))
        return [neckPiece, below].filter { !$0.isEmpty }
    }

    private func bodyFrame(for state: IslandState) -> CGRect {
        let metrics = screen.metrics
        let belowBar = screen.barHeight - metrics.notch.height
        switch state {
        case .hidden, .collapsed:
            return metrics.notch
        case .compact:
            return earsFrame
        case .banner, .preview:
            let size = IslandMetrics.bannerContentSize
            return IslandGeometry.dropFrame(metrics, contentSize: CGSize(width: size.width, height: size.height + belowBar))
        case .expanded:
            let size = IslandMetrics.trayContentSize
            return IslandGeometry.dropFrame(metrics, contentSize: CGSize(width: size.width, height: size.height + belowBar))
        }
    }

    /// The panel grows to the target before the body animates and shrinks only after
    /// the body has retracted, so the window is never resized mid-animation.
    func render(_ state: IslandState, body target: CGRect) {
        transitionTask?.cancel()
        let reduceMotion = controller.reduceMotion
        let animation = IslandMetrics.animation(reduceMotion: reduceMotion)
        let wait = IslandMetrics.transitionWait(reduceMotion: reduceMotion)
        if state.drawsPanel {
            show(state, body: target, neck: appliedNeck, animation: animation, wait: wait)
        } else {
            retract(to: state, body: target, animation: animation, wait: wait)
        }
    }

    /// Retracts the body into the notch, then closes the panel and drops its rects from the
    /// reveal exclusion. Closing releases the panel, so an idle Island holds no panel at all.
    private func retract(to state: IslandState, body target: CGRect, animation: Animation?, wait: Duration) {
        guard let panel, panel.isVisible else {
            model.state = state
            model.bodyFrame = target
            model.neckFrame = nil
            if self.panel != nil {
                closePanel()
            } else {
                excludedPieces = []
            }
            return
        }
        let sleep = controller.transitionSleep
        transitionTask = Task { [weak self] in
            guard let self else { return }
            withAnimation(animation) {
                self.model.bodyFrame = target
                self.model.neckFrame = nil
                self.model.state = state
            }
            await sleep(wait)
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
            closePanel()
        }
    }

    /// Closes the panel at once, with no retract, as when the bar is gone and the Island hides.
    func closePanelNow() {
        transitionTask?.cancel()
        model.state = appliedState
        model.bodyFrame = appliedBody
        model.neckFrame = nil
        closePanel()
    }

    /// Closes and releases the panel, drops its rects from the reveal exclusion, and ends a
    /// first show it never finished.
    private func closePanel() {
        panel?.close()
        panel = nil
        excludedPieces = []
        endFirstShow()
        // The panel took any pointer inside it with it; settle on where the pointer is now.
        recheckPointer()
        controller.unitDidChangeState(self)
    }

    /// The modules whose views a state draws: the ears' activities, the banner, or the tray's
    /// selected page. Sorted, without repeats.
    func drawnModules(for state: IslandState) -> [ModuleID] {
        let modules: [ModuleID?] = switch state {
        case .hidden, .collapsed: []
        case .compact: [model.leading?.module, model.trailing?.module, model.center?.module]
        case .banner: [model.banner?.module]
        case .preview: [model.previewed?.module]
        case .expanded: [(model.pages.first { $0.id == model.selectedPage } ?? model.pages.first)?.id]
        }
        return Set(modules.compactMap(\.self)).sorted { $0.rawValue < $1.rawValue }
    }

    func preparePanelModel() {
        model.panelFrame = screen.metrics.notch
        model.bodyFrame = screen.metrics.notch
        model.onBackgroundTap = { [weak self] in self?.handle(.clicked) }
        model.onPageChange = { [weak self] in
            guard let self, appliedState == .expanded else { return }
            bindPage(requested: nil)
            if model.state == .expanded { reportFirstShowContent(for: .expanded) }
            controller.onVisibleContentChange?()
        }
    }

    func reportFirstShowContent(for state: IslandState) {
        guard let firstShowOrderIn else { return }
        let modules = drawnModules(for: state)
        guard modules != lastFirstShowContent else { return }
        lastFirstShowContent = modules
        controller.panelWillShow(orderIn: firstShowOrderIn, drawing: modules)
    }

    /// Tells the glue the panel's show has ended, once per order-in.
    func endFirstShow() {
        guard let orderIn = firstShowOrderIn else { return }
        firstShowOrderIn = nil
        lastFirstShowContent = nil
        controller.panelDidShow(orderIn: orderIn)
    }

    /// Grows the panel to cover both frames, animates the body, then trims the panel and the
    /// reveal exclusion to the new body.
    private func show(_ state: IslandState, body target: CGRect, neck: CGRect?, animation: Animation?, wait: Duration) {
        let panel = panel ?? makePanel()
        let wasVisible = panel.isVisible
        // Integral, as the panel's frame is, so the model's panel frame and the window's agree.
        let union = (wasVisible ? model.panelFrame : screen.metrics.notch).union(target).integral
        if !wasVisible {
            model.bodyFrame = screen.metrics.notch
            firstShowOrderIn = UUID()
        }
        reportFirstShowContent(for: state)
        model.panelFrame = union
        let targetPieces = pieces(body: target, neck: neck)
        excludedPieces = (wasVisible ? excludedPieces : []) + targetPieces
        panel.place(union)
        panel.refreshHover()
        if !wasVisible {
            panel.orderFrontRegardless()
        }
        let sleep = controller.transitionSleep
        transitionTask = Task { [weak self] in
            guard let self else { return }
            if !wasVisible {
                // One frame between ordering in and growing, so the body grows out of
                // the notch instead of appearing at full size.
                await sleep(.milliseconds(16))
                guard !Task.isCancelled else { return }
            }
            withAnimation(animation) {
                self.model.bodyFrame = target
                self.model.neckFrame = neck
                self.model.state = state
            }
            await sleep(wait)
            guard !Task.isCancelled else { return }
            model.panelFrame = target.integral
            panel.place(target.integral)
            excludedPieces = targetPieces
            controller.unitDidChangeState(self)
            // Whichever show grows to its target uncancelled ends the order-in's show; one cut
            // short by a newer show leaves that to the newer one.
            endFirstShow()
        }
    }
}
