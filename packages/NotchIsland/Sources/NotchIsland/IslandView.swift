//
//  IslandView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// What the Island draws, supplied by the app glue. The shell never looks inside a
/// module's content; it only asks the owning module for the view.
@MainActor
public struct IslandContent {
    public var compactView: (ActivityID, ActivityLane) -> AnyView?
    public var bannerView: (ActivityID) -> AnyView?
    /// A live activity's preview while the pointer rests on it (NS-SURF-018), or nil to show
    /// its compact view instead.
    public var previewView: (ActivityID) -> AnyView?
    /// Whether resting the pointer on an activity may preview it: false for the shell's own,
    /// such as the tour's ear, which no preview draws.
    public var previewable: (ActivityID) -> Bool
    /// The tray's pages, in the user's order.
    public var pages: () -> [NotchTrayPage]
    /// The page the tray opens on (NS-SURF-007), or nil for the first.
    public var defaultPage: () -> ModuleID?
    /// The page a tray opened by a drag shows, a module that takes drops, or nil for the default.
    public var dropPage: () -> ModuleID?
    /// What an empty tray says, already localized by the app.
    public var emptyTrayMessage: String
    /// The tray's name for VoiceOver, already localized by the app.
    public var accessibilityLabel: String

    public init(
        compactView: @escaping (ActivityID, ActivityLane) -> AnyView?,
        bannerView: @escaping (ActivityID) -> AnyView?,
        pages: @escaping () -> [NotchTrayPage],
        defaultPage: @escaping () -> ModuleID?,
        dropPage: @escaping () -> ModuleID? = { nil },
        previewView: @escaping (ActivityID) -> AnyView? = { _ in nil },
        previewable: @escaping (ActivityID) -> Bool = { _ in true },
        emptyTrayMessage: String,
        accessibilityLabel: String
    ) {
        self.compactView = compactView
        self.bannerView = bannerView
        self.previewView = previewView
        self.previewable = previewable
        self.pages = pages
        self.defaultPage = defaultPage
        self.dropPage = dropPage
        self.emptyTrayMessage = emptyTrayMessage
        self.accessibilityLabel = accessibilityLabel
    }
}

/// One Island's drawn state. Frames are in AppKit's global coordinates.
@MainActor
@Observable
final class IslandModel {
    var content: IslandContent
    var notch: CGRect
    /// The menu bar's height on this screen; the open body stays narrow within it.
    var barHeight: CGFloat
    var panelFrame: CGRect = .zero
    var bodyFrame: CGRect = .zero
    /// The body's width within the menu bar's band while open, the notch and its ears; nil
    /// while compact or collapsed.
    var neckFrame: CGRect?
    @ObservationIgnored var onBackgroundTap: () -> Void = {
        // Set by the Island unit.
    }
    var state = IslandState.collapsed
    /// Whether this Island is the Floating Capsule, whose compact body is a pill inside the bar.
    var isCapsule = false
    /// The display this Island is on, for the tray page's environment (`\.notchDisplayID`).
    var displayID: CGDirectDisplayID?
    var appearance = IslandAppearance.black

    /// The opaque band above the material, or nil when the whole shape is opaque.
    var glassInset: CGFloat? {
        switch appearance {
        case .black: nil
        case .blackToGlass: state == .expanded ? barHeight : nil
        case .glass: 0
        }
    }
    var leading: ActivityID?
    var trailing: ActivityID?
    /// The capsule's one compact activity.
    var center: ActivityID?
    var banner: ActivityID?
    var pages: [NotchTrayPage] = []
    var pageID = UUID()
    var trayInteraction = NotchTrayInteraction()
    @ObservationIgnored var onPageChange: (() -> Void)?
    var selectedPage: ModuleID? {
        didSet {
            if selectedPage != oldValue { onPageChange?() }
        }
    }

    init(content: IslandContent, notch: CGRect, barHeight: CGFloat) {
        self.content = content
        self.notch = notch
        self.barHeight = barHeight
    }

    /// Keep the hovered ear selected while moving down into its preview.
    var previewsLeading = false

    var previewed: ActivityID? {
        if previewsLeading, let leading { return leading }
        return trailing ?? center ?? leading
    }

    /// The shape the body is drawn as, in the body's own coordinates.
    var shape: IslandShape {
        let body = bodyFrame
        let isOpen = state == .expanded || state == .banner || state == .preview
        let neck = neckFrame ?? body
        return IslandShape(
            neckLeft: max(0, neck.minX - body.minX),
            neckRight: max(0, body.maxX - neck.maxX),
            neckHeight: neckFrame == nil ? 0 : barHeight,
            isPill: isCapsule && !isOpen,
            shoulderRadius: IslandMetrics.shoulderRadius,
            bottomRadius: isOpen ? IslandMetrics.openBottomRadius : IslandMetrics.compactBottomRadius
        )
    }
}

/// The silhouette and whatever the current state shows inside it.
struct IslandView: View {
    let model: IslandModel

    var body: some View {
        let panel = model.panelFrame
        let body = model.bodyFrame
        let shape = model.shape
        ZStack(alignment: .topLeading) {
            // No shadow: its faint pixels would take clicks meant for the menu bar beside the neck.
            ZStack(alignment: .top) {
                // A click on the body's background opens or closes the tray. Open, the gesture is on
                // the background alone, under the tray's content, so a module's controls, AppKit
                // views included (the Shelf's files), take their own clicks and never close it; an
                // AppKit view passes a click on empty space up (`islandBackgroundTap:`). Compact
                // and banner content take the tap themselves, so clicking an ear opens the tray.
                shape
                    .fill(.black)
                    .contentShape(shape)
                    .onTapGesture { model.onBackgroundTap() }
                if let inset = model.glassInset {
                    IslandGlass(barHeight: inset, height: body.height)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                content(bodyWidth: body.width)
                    .frame(width: body.width, height: body.height, alignment: .top)
                    .clipShape(shape)
            }
            .frame(width: body.width, height: body.height)
            .offset(x: body.minX - panel.minX, y: panel.maxY - body.maxY)
        }
        .frame(width: panel.width, height: panel.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }

    /// The module's preview, or its compact view, larger, when it has none.
    @ViewBuilder
    private func preview(_ activity: ActivityID) -> some View {
        if let view = model.content.previewView(activity) {
            view
        } else if let view = model.content.compactView(activity, model.trailing == activity ? .trailing : model.center == activity ? .center : .leading) {
            view
                .scaleEffect(1.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func content(bodyWidth: CGFloat) -> some View {
        switch model.state {
        case .expanded:
            tray
                .padding(.top, model.barHeight)
                .transition(.opacity)
        case .banner:
            if let banner = model.banner, let view = model.content.bannerView(banner) {
                view
                    .padding(.top, model.barHeight)
                    .padding(.horizontal, 16)
                    .contentShape(Rectangle())
                    .onTapGesture { model.onBackgroundTap() }
                    .transition(.opacity)
            }
        case .preview:
            if let activity = model.previewed {
                preview(activity)
                    .padding(.top, model.barHeight)
                    .padding(.horizontal, 16)
                    .contentShape(Rectangle())
                    .onTapGesture { model.onBackgroundTap() }
                    .transition(.opacity)
            }
        case .compact:
            Group {
                if model.isCapsule {
                    capsuleCompact(bodyWidth: bodyWidth)
                } else {
                    compact(bodyWidth: bodyWidth)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.onBackgroundTap() }
            .transition(.opacity)
        case .hidden, .collapsed:
            EmptyView()
        }
    }

    private func compact(bodyWidth: CGFloat) -> some View {
        let leftEar = max(0, model.notch.minX - model.bodyFrame.minX)
        let rightEar = max(0, model.bodyFrame.maxX - model.notch.maxX)
        return HStack(spacing: 0) {
            ear(model.leading, lane: .leading, width: leftEar)
            Color.clear.frame(width: model.notch.width)
            ear(model.trailing, lane: .trailing, width: rightEar)
        }
        .frame(width: bodyWidth, height: model.notch.height)
    }

    /// The capsule's activity fills the pill, clear of its rounded ends.
    private func capsuleCompact(bodyWidth: CGFloat) -> some View {
        let height = model.bodyFrame.height
        return Group {
            if let activity = model.center, let view = model.content.compactView(activity, .center) {
                view
            } else {
                Color.clear
            }
        }
        .padding(.horizontal, height / 2)
        .frame(width: bodyWidth, height: height)
    }

    @ViewBuilder
    private func ear(_ activity: ActivityID?, lane: ActivityLane, width: CGFloat) -> some View {
        Group {
            if let activity, let view = model.content.compactView(activity, lane) {
                view
            } else {
                Color.clear
            }
        }
        .frame(width: width, height: model.notch.height)
    }

    private var tray: some View {
        VStack(spacing: 10) {
            if model.pages.count > 1 {
                HStack(spacing: 6) {
                    ForEach(model.pages) { page in
                        Button {
                            model.selectedPage = page.id
                        } label: {
                            Label(page.title, systemImage: page.systemImage)
                                .labelStyle(.iconOnly)
                                .padding(6)
                                .background(page.id == model.selectedPage ? Color.white.opacity(0.18) : .clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(page.title)
                        .accessibilityLabel(page.title)
                    }
                }
            }
            if let page = model.pages.first(where: { $0.id == model.selectedPage }) ?? model.pages.first {
                page.content()
                    .id(model.pageID)
                    .environment(\.notchTrayInteraction, model.trayInteraction)
                    .environment(\.notchSurface, model.isCapsule ? .capsule : .notch)
                    .environment(\.notchDisplayID, model.displayID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(model.content.emptyTrayMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.content.accessibilityLabel)
    }
}
