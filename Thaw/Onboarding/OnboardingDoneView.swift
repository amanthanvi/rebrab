//
//  OnboardingDoneView.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The last onboarding page: how to hide and show items, and the settings worth choosing on day one.
/// Launch at Login and the shortcut apply at once, as in Settings.
struct OnboardingDoneView: View {
    @Environment(AppState.self) private var appState
    /// Previews pass one that never reaches ServiceManagement.
    var launchAtLogin: LaunchAtLoginSetting?
    var importOutcome = OnboardingImportOffer.Outcome.pending
    let onAccessLost: () -> Void
    let onFinish: (OnboardingDestination) -> Void

    private var offersReview: Bool {
        importOutcome == .profilesAdded && appState.canReviewImportedProfiles
    }

    var body: some View {
        OnboardingPage {
            VStack(spacing: 0) {
                content
            }
        } footer: {
            OnboardingQuitButton(help: "Quit \(Constants.displayName) without finishing setup")
            Spacer()
            if offersReview {
                Button("Review Profiles") { finish(.profiles) }
                    .accessibilityHint(Text("Opens Profiles in All Settings without applying a profile."))
            }
            OnboardingContinueButton(title: "Open Settings") { finish(.settings) }
        }
        .onChange(of: appState.permissions.permissionsState, initial: true) { _, state in
            // A grant may have gone while the welcome or the import sheet was up.
            if state == .missing { onAccessLost() }
        }
    }

    @ViewBuilder
    private var content: some View {
        Text("How to use \(Constants.displayName)")
            .font(ThawType.display)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)

        iconNote

        howItWorks
            .padding(.top, ThawSpacing.gutter)

        choices
            .padding(.top, ThawSpacing.section)

        Group {
            if offersReview {
                Text("Review Profiles opens All Settings. To use a profile, click Apply beside its name.")
            } else {
                Text("In Simple Mode, click All Settings in the toolbar to see more options.")
            }
        }
        .font(ThawType.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 420)
        .padding(.top, ThawSpacing.gutter)
    }

    /// The one note when macOS hasn't shown the icon (#126): a full menu bar has no room for a new item, and the user's way in is
    /// then this window or opening the app again.
    static func iconNote(for registration: ControlRegistration?) -> LocalizedStringResource? {
        guard registration == .absent || registration == .folded else { return nil }
        return LocalizedStringResource(
            "Your menu bar is full, so macOS hasn’t shown \(Constants.displayName)’s icon yet. Turn off an item in System Settings \(Constants.menuArrow) Menu Bar to make room.",
            comment: "Onboarding note when Rebrab's own icon isn't on the menu bar because the menu bar is full"
        )
    }

    @ViewBuilder
    private var iconNote: some View {
        if appState.settings.general.showThawIcon, let note = Self.iconNote(for: appState.itemManager.controlRegistration) {
            VStack(spacing: ThawSpacing.base) {
                Text(note)
                    .font(ThawType.body)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Menu Bar Settings") { Constants.openMenuBarSystemSettings() }
            }
            .frame(maxWidth: 440)
            .padding(.top, ThawSpacing.gutter)
        }
    }

    private var howItWorks: some View {
        let registration = appState.itemManager.controlRegistration
        let showsIcon = appState.settings.general.showThawIcon && registration != .parked && registration?.publishesWithoutIcon != true
        return VStack(alignment: .leading, spacing: ThawSpacing.base) {
            step("hand.draw", SimpleModeHowItWorks.hide)
            step("cursorarrow.click", SimpleModeHowItWorks.show(
                showsIcon: showsIcon,
                showsOnClick: appState.settings.visibility.showOnClick
            ))
        }
        .frame(maxWidth: 440, alignment: .leading)
    }

    private func step(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(ThawInk.supporting)
        }
        .font(ThawType.body)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.row) {
            LaunchAtLoginRow(setting: launchAtLogin)
                .toggleStyle(.thawCheckbox)
            if appState.canOrganizeAfterSetup {
                VStack(alignment: .leading, spacing: ThawSpacing.compact) {
                    Button("Organize Menu Bar…") { finish(.organize) }
                        .buttonStyle(.settingsGlass)
                    Text("Finish setup in Layout. Drag items or choose Organize to put them in their saved order.")
                        .font(ThawType.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let hotkey = appState.settings.hotkeys.hotkey(withAction: .toggleHiddenSection) {
                HotkeyRecorder(hotkey: hotkey) {
                    Text("Shortcut to show and hide")
                }
                // Outside a Form nothing caps its height, and its symbol grows to fill the page.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(ThawSpacing.gutter)
        .frame(maxWidth: 440, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func finish(_ destination: OnboardingDestination) {
        guard ThawPermissionsView.prepareToContinue(appState.permissions) else { return }
        onFinish(destination)
    }
}

#if DEBUG
    #Preview("How to use") {
        OnboardingDoneView(launchAtLogin: OnboardingPreview.launchAtLogin(), onAccessLost: {}, onFinish: { _ in })
            .environment(OnboardingPreview.appState())
            .onboardingPreviewFrame()
    }
#endif
