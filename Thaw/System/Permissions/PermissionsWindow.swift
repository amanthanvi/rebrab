//
//  PermissionsWindow.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// Resolve the stage once per opening in onAppear; init cannot read the environment and would retain launch-time state.
/// Holding it in state prevents the "seen" write from switching to recovery before dismissal.
private struct PermissionsFlowView: View {
    @Environment(AppState.self) private var appState
    @Binding var requiresSetupFinish: Bool
    @State private var stage: OnboardingSequencer.Stage?
    @State private var canImportOverDefaults = false
    @State private var isStartupRecovery = false

    var body: some View {
        Group {
            switch stage {
            case let .onboarding(skipsAccessStep):
                ThawOnboardingView(
                    skipsAccessStep: skipsAccessStep,
                    canImportOverDefaults: canImportOverDefaults,
                    onFinish: appState.finishOnboarding
                )
            case .recovery:
                ThawPermissionsView(
                    isStartupRecovery: isStartupRecovery,
                    onGranted: { await appState.requestAccessRecoveryFinishOutcome(automatic: true) },
                    onContinue: { appState.finishAccessRecovery() }
                )
            case .placement:
                HiddenItemsPlacementQuestion { appState.dismissWindow(.permissions) }
            case .none?:
                // Close mistaken openings on the next turn rather than leaving an empty window.
                EmptyView()
                    .onAppear {
                        appState.dismissWindow(.permissions)
                    }
            case nil:
                // Shows nothing rather than the wrong screen while the stage resolves.
                Color.clear
            }
        }
        // As tall as each page, so the window has no empty space and grows with Larger Text.
        .frame(width: ThawOnboardingWindowMetrics.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: resolveStage)
        // Takes Light or Dark from the Settings choice. Black's background is for Settings, so
        // onboarding keeps its own and only draws dark.
        .settingsTheme(appState.settings.general.settingsAppearance, drawsBackground: false)
    }

    /// Consume replay once per opening so later permission recovery does not repeat the tour.
    private func resolveStage() {
        guard stage == nil else { return }
        let replayRequested = appState.replayRequested
        appState.replayRequested = false
        canImportOverDefaults = OnboardingImportOffer.canImportOverDefaults(replayRequested: replayRequested)
        isStartupRecovery = appState.pendingAccessRecovery
        let resolved = appState.onboardingStage(replayRequested: replayRequested)
        requiresSetupFinish = resolved.requiresSetupFinish(replayRequested: replayRequested)
        stage = resolved
    }
}

/// The window that hosts onboarding and the access recovery screen.
struct PermissionsWindow: Scene {
    let appState: AppState
    @State private var hostedWindow: NSWindow?
    @State private var requiresSetupFinish = false

    private var awaitingFinish: Bool {
        requiresSetupFinish || appState.pendingAccessRecovery
    }

    /// Closing before the host accepts setup or recovery can leave Rebrab running with no menu bar controls.
    static func allowsUserClose(
        permissionsState: AppPermissions.PermissionsState,
        pendingAccessRecovery: Bool
    ) -> Bool {
        permissionsState != .missing && !pendingAccessRecovery
    }

    @MainActor
    static func applyClosePolicy(
        to window: NSWindow,
        permissionsState: AppPermissions.PermissionsState,
        pendingAccessRecovery: Bool
    ) {
        let closable = allowsUserClose(
            permissionsState: permissionsState,
            pendingAccessRecovery: pendingAccessRecovery
        )
        window.standardWindowButton(.closeButton)?.isHidden = !closable
        if closable {
            window.styleMask.insert(.closable)
        } else {
            window.styleMask.remove(.closable)
        }
    }

    var body: some Scene {
        ThawWindow(id: .permissions, appState: appState) {
            PermissionsFlowView(requiresSetupFinish: $requiresSetupFinish)
                .onWindowChange { window in
                    hostedWindow = window
                    guard let window else {
                        return
                    }
                    // Closing without required grants or pending host ack would strand the app with an inert engine.
                    Self.applyClosePolicy(
                        to: window,
                        permissionsState: appState.permissions.permissionsState,
                        pendingAccessRecovery: awaitingFinish
                    )
                    window.standardWindowButton(.zoomButton)?.isHidden = true
                    if let contentView = window.contentView {
                        withMutableCopy(of: contentView.safeAreaInsets) { insets in
                            insets.bottom = -insets.bottom
                            insets.left = -insets.left
                            insets.right = -insets.right
                            insets.top = -insets.top
                            contentView.additionalSafeAreaInsets = insets
                        }
                    }
                }
                .onChange(of: awaitingFinish) { _, pending in
                    guard let hostedWindow else { return }
                    Self.applyClosePolicy(
                        to: hostedWindow,
                        permissionsState: appState.permissions.permissionsState,
                        pendingAccessRecovery: pending
                    )
                }
                .onChange(of: appState.permissions.permissionsState) { _, state in
                    guard let hostedWindow else { return }
                    Self.applyClosePolicy(
                        to: hostedWindow,
                        permissionsState: state,
                        pendingAccessRecovery: awaitingFinish
                    )
                }
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .environment(appState)
        .environment(appState.permissions)
    }
}
