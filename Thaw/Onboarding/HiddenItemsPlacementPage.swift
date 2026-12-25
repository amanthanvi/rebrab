//
//  HiddenItemsPlacementPage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The question alone, for someone already set up. It counts as asked once it shows, so closing its window, or quitting,
/// keeps their settings and doesn't bring it back.
struct HiddenItemsPlacementQuestion: View {
    @Environment(AppState.self) private var appState
    let onFinish: () -> Void

    var body: some View {
        HiddenItemsPlacementPage(isSetup: false, onContinue: onFinish)
            .onAppear { appState.settings.displaySettings.noteAskedForPlacement() }
    }
}

/// Where hidden items open, asked in setup and once after an update. Continue applies it to every display.
struct HiddenItemsPlacementPage: View {
    @Environment(AppState.self) private var appState
    let isSetup: Bool
    let onContinue: () -> Void

    @State private var choice = HiddenItemsPlacement.bar
    @State private var hover = HoverChoice.offered(isOn: false, area: .icon)

    var body: some View {
        OnboardingPage {
            VStack(spacing: 0) {
                Text("Where should hidden items appear?")
                    .font(ThawType.display)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                HStack(alignment: .top, spacing: ThawSpacing.row) {
                    ForEach(HiddenItemsPlacement.allCases) { placement in
                        PlacementCard(placement: placement, isSelected: choice == placement) { choice = placement }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, ThawSpacing.section)

                Toggle(isOn: $hover.isOn) { Text(hover.label) }
                    .toggleStyle(.thawCheckbox)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, ThawSpacing.gutter)

                Group {
                    if appState.profileManager.profiles.isEmpty {
                        Text("You can change this for each display in Settings \(Constants.menuArrow) \(Constants.displayName) Bar.")
                    } else {
                        Text("You can change this for each display in Settings \(Constants.menuArrow) \(Constants.displayName) Bar. Saved profiles keep their own choice.")
                    }
                }
                .font(ThawType.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, ThawSpacing.row)
            }
        } footer: {
            if isSetup {
                OnboardingQuitButton(help: "Quit \(Constants.displayName) without finishing setup")
            }
            Spacer()
            OnboardingContinueButton(title: "Continue", action: apply)
        }
        .onAppear {
            // Only a replayed setup starts on the choice in use; the question alone always suggests the Bar.
            choice = isSetup ? appState.settings.displaySettings.suggestedPlacement ?? .bar : .bar
            hover = .offered(isOn: appState.settings.visibility.showOnHover, area: appState.settings.visibility.hoverArea)
        }
    }

    private func apply() {
        appState.settings.displaySettings.choosePlacement(choice)
        hover.apply(to: appState.settings.visibility)
        onContinue()
    }
}

/// The one hover question worth asking: whether to turn it on, or, where it already answers to the whole menu bar,
/// whether to keep it to the icon.
struct HoverChoice: Equatable {
    enum Offer {
        case turnOn
        case keepToIcon
    }

    var offer: Offer
    var isOn: Bool

    static func offered(isOn: Bool, area: HoverRevealArea) -> Self {
        isOn && area == .menuBar ? Self(offer: .keepToIcon, isOn: false) : Self(offer: .turnOn, isOn: isOn)
    }

    var label: LocalizedStringResource {
        switch offer {
        case .turnOn: "Also open them when I hover over the Rebrab icon"
        case .keepToIcon: "Hover only over the Rebrab icon, not empty menu bar space"
        }
    }

    @MainActor
    func apply(to settings: VisibilitySettings) {
        guard isOn || offer == .turnOn else { return }
        settings.showOnHover = isOn
        if isOn { settings.hoverArea = .icon }
    }
}

/// One answer: a drawing of the menu bar with hidden items in place, and what it means.
private struct PlacementCard: View {
    let placement: HiddenItemsPlacement
    let isSelected: Bool
    let select: () -> Void

    private var title: LocalizedStringResource {
        switch placement {
        case .bar: "Below the menu bar"
        case .menuBar: "In the menu bar"
        }
    }

    private var detail: LocalizedStringResource {
        switch placement {
        case .bar: "In the Rebrab Bar, under the icon. Best with a notch or a full menu bar."
        case .menuBar: "Next to your other icons. macOS puts any that don’t fit behind »."
        }
    }

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: ThawSpacing.compact) {
                PlacementDrawing(placement: placement)
                    .frame(height: 52)
                    .accessibilityHidden(true)
                Text(title)
                    .font(ThawType.heading)
                Text(detail)
                    .font(ThawType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .padding(ThawSpacing.row)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: shape)
            .overlay { shape.strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isSelected ? 2 : 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
    }
}

/// The right end of a menu bar: icons that always show in white, hidden ones in orange.
private struct PlacementDrawing: View {
    let placement: HiddenItemsPlacement

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 5) {
                Spacer()
                if placement == .menuBar { dots(.orange, count: 3) }
                dots(.white, count: 3)
            }
            .padding(.horizontal, 8)
            .frame(height: 16)
            .background(.black.opacity(0.55))

            if placement == .bar {
                HStack(spacing: 5) { dots(.orange, count: 5) }
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.trailing, 18)
            }
            Spacer(minLength: 0)
        }
        .background(.tint.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func dots(_ color: Color, count: Int) -> some View {
        ForEach(0 ..< count, id: \.self) { _ in
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 8, height: 8)
        }
    }
}

#if DEBUG
    #Preview("Where hidden items appear") {
        HiddenItemsPlacementPage(isSetup: true, onContinue: { /* Preview only. */ })
            .environment(OnboardingPreview.appState())
            .onboardingPreviewFrame()
    }
#endif
