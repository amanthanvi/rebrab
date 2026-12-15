//
//  NotchTourView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// One step of the notch tour: a heading, its text, and Back, Next and Skip tour. Opaque black
/// with white text whatever the Island's appearance, so Reduce Transparency and Increase Contrast
/// change nothing; steps cross-fade under Reduce Motion and slide otherwise.
struct NotchTourCallout: View {
    let tour: NotchTourController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let step = tour.step, let heading = tour.heading {
                VStack(alignment: .leading, spacing: 6) {
                    Text(heading)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(step.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .id(step)
                .transition(reduceMotion ? .opacity : .push(from: .trailing))
                buttons(isLast: step == tour.steps.last)
            }
        }
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
        .foregroundStyle(.white)
        .background(.black, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.35)))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Notch tour"))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.35), value: tour.index)
    }

    private func buttons(isLast: Bool) -> some View {
        HStack {
            if !isLast {
                Button("Skip Tour") { tour.end() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            if tour.index > 0 {
                Button("Back") { tour.back() }
            }
            Button(isLast ? "Done" : "Next") { tour.next() }
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
    }
}

/// What the tour's ear activity draws in the ear: a mark, named for VoiceOver as the tour's.
struct NotchTourEar: View {
    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(Text("Notch tour: live activities show here"))
    }
}

/// The tour's window: a non-activating panel at the Island's level. Showing it never makes
/// Rebrab active or takes the key window; a click into it makes it key, so the keyboard reaches
/// it only then, and Escape skips the tour.
final class NotchTourPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        canHide = false
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        // The Island's own level and Spaces behaviour, so the callout sits with the notch.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    override func cancelOperation(_: Any?) {
        onCancel?()
    }

    /// Stays below the notch, where it's put, even in the menu bar's band.
    override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Draws the tour's callouts: one panel, made at the tour's first step and closed at its end.
@MainActor
final class NotchTourPresenter {
    private let tour: NotchTourController
    /// The rect a step points at and its screen's frame, in AppKit coordinates; nil when no
    /// shown Island has it.
    private let anchor: (NotchTour.Step) -> (rect: CGRect, screenFrame: CGRect)?
    private var panel: NotchTourPanel?
    /// The callout's size for the step showing: by default a fresh hosting view's, which reads the
    /// step now, as the HUD measures. Tests give one, since an offscreen measure isn't the real one.
    private let measure: () -> CGSize

    init(
        tour: NotchTourController,
        measure: (() -> CGSize)? = nil,
        anchor: @escaping (NotchTour.Step) -> (rect: CGRect, screenFrame: CGRect)?
    ) {
        self.tour = tour
        self.anchor = anchor
        self.measure = measure ?? { NSHostingView(rootView: NotchTourCallout(tour: tour)).fittingSize }
    }

    var window: NSWindow? {
        panel
    }

    func show(_ step: NotchTour.Step?) {
        guard let step, (anchor(step) ?? anchor(.tray)) != nil else {
            panel?.orderOut(nil)
            panel?.close()
            panel = nil
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        place(panel, for: step)
        panel.orderFrontRegardless()
    }

    /// Sizes the panel to its step and hangs it under what the step points at, so it grows
    /// downwards, away from the notch.
    private func place(_ panel: NotchTourPanel, for step: NotchTour.Step) {
        guard let place = anchor(step) ?? anchor(.tray) else { return }
        let frame = NotchTour.calloutFrame(size: measure(), under: place.rect, screenFrame: place.screenFrame).integral
        if frame != panel.frame {
            panel.setFrame(frame, display: true)
        }
    }

    private func makePanel() -> NotchTourPanel {
        let panel = NotchTourPanel()
        panel.onCancel = { [weak tour] in tour?.end() }
        // Only the presenter sizes the panel: as the content view, a hosting view resizes its
        // window after layout (it grew this one up from the anchor's centre), so it sits in a
        // plain view that fills the panel, as the HUD's does.
        panel.contentView = PanelContent(hosting: NSHostingView(rootView: NotchTourCallout(tour: tour)))
        return panel
    }

    /// Reads the heading to VoiceOver without moving its cursor.
    static func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }
}

/// Settings › Notch's "Show the notch tour", with why it can't show when it can't.
struct NotchTourReplayRow: View {
    let tour: NotchTourController

    var body: some View {
        LabeledContent {
            Button("Show the Notch Tour") { tour.replay() }
        } label: {
            Text("Notch tour")
            if let message = tour.replayMessage {
                Text(message)
            }
        }
        .settingsSearchAnchor("notch.tour")
        .annotation("A short walk through the tray, the ears and what else is on, shown at the notch.")
    }
}
