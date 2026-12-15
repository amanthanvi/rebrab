//
//  OnboardingPermissionsView.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// The permissions window's list, for first-launch onboarding and for startup recovery when a grant went
/// missing. Onboarding lists what Rebrab needs plus the layout file; recovery adds every optional one.
struct ThawPermissionsView: View {
    enum Mode {
        /// First launch: the required permissions and the layout-table grant.
        case onboarding
        /// Startup recovery: every permission, the optional ones in their own group.
        case recovery
    }

    @Environment(AppPermissions.self) private var permissions

    private let mode: Mode
    private let onContinue: () -> Void
    private let onGranted: (() async -> RecoveryAutoFinish.AttemptOutcome)?
    @State private var autoFinish: RecoveryFinishRequest

    /// - Parameters:
    ///   - mode: Defaults to Mode.recovery.
    ///   - isStartupRecovery: True when opened because startup left the engine inert awaiting Accessibility (wringer 04#1.5, RC6),
    ///     seeding `sawMissing` so a grant landing before the window appeared still auto-finishes.
    ///   - onGranted: Recovery only: called when the required grants land and returns host acknowledgement outcome (ONB-019, Sol 4).
    ///   - onContinue: Called once the user has finished with the step.
    init(
        mode: Mode = .recovery,
        isStartupRecovery: Bool = false,
        onGranted: (() async -> RecoveryAutoFinish.AttemptOutcome)? = nil,
        onContinue: @escaping () -> Void
    ) {
        self.mode = mode
        self.onGranted = onGranted
        self.onContinue = onContinue
        let state = Self.initialAutoFinish(isStartupRecovery: isStartupRecovery)
        _autoFinish = State(initialValue: RecoveryFinishRequest(state: state))
    }

    /// Seeds `sawMissing` when opened for startup recovery so a grant landing before the screen appears still auto-finishes (RC6).
    static func initialAutoFinish(isStartupRecovery: Bool) -> RecoveryAutoFinish {
        RecoveryAutoFinish(sawMissing: isStartupRecovery)
    }

    /// While a prompt, the layout-file panel or a link's approval dialog is up, the automatic finish waits for it.
    static func finishIsHeld(permissions: [Permission], dialogUp: Bool) -> Bool {
        permissions.contains(where: \.awaitingPromptAnswer) || dialogUp
    }

    /// Only the access screen finishes by itself; the welcome waits for its Continue.
    static func finishesByItself(_ mode: Mode) -> Bool {
        mode == .recovery
    }

    /// What Continue reads first, in both modes: the preflight only. The async probe can raise a Screen Recording prompt
    /// this page never mentioned; it stays behind the Screen Recording row's own Grant.
    static func prepareToContinue(_ permissions: AppPermissions) -> Bool {
        permissions.refreshPermissionsState()
        return permissions.permissionsState != .missing
    }

    private var requiredGranted: Bool {
        permissions.permissionsState != .missing
    }

    private var headerMessage: LocalizedStringResource {
        switch mode {
        case .onboarding:
            "Turn on Accessibility for \(Constants.displayName) in System Settings. You can hide and show items without granting layout access."
        case .recovery:
            "Turn Accessibility back on for \(Constants.displayName) in System Settings. This window closes when access returns."
        }
    }

    /// Screen Recording and Per-app hiding stay out of the first-run permission request.
    static func optionalPermissions(for mode: Mode, in permissions: AppPermissions) -> [Permission] {
        switch mode {
        case .onboarding: [permissions.fullDiskAccess]
        case .recovery: permissions.allPermissions.filter { !$0.isRequired }
        }
    }

    var body: some View {
        OnboardingPage {
            VStack(spacing: ThawSpacing.gutter) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)

                OnboardingHeader(title: Text("Allow access"), message: Text(headerMessage))

                lists
            }
        } footer: {
            footer
        }
        .onAppear {
            // Preflight only: appearing must never raise a Screen Recording prompt.
            permissions.refreshPermissionsState()
        }
        .onChange(of: autoFinishInputs, initial: true) { _, inputs in
            guard Self.finishesByItself(mode), let onGranted else { return }
            autoFinish.note(
                inputs,
                refresh: {
                    permissions.refreshPermissionsState()
                    return autoFinishInputs
                },
                send: onGranted
            )
        }
        .onDisappear(perform: autoFinish.cancel)
    }

    private var lists: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.compact) {
            groupTitle("Required")
            PermissionList(permissions: permissions.requiredPermissions)
            groupTitle("Optional")
                .padding(.top, ThawSpacing.base)
            PermissionList(permissions: Self.optionalPermissions(for: mode, in: permissions))
        }
    }

    private func groupTitle(_ title: LocalizedStringResource) -> some View {
        Text(title)
            .font(ThawType.sublabel.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.leading, ThawSpacing.inset)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var footer: some View {
        // The window has no close button while access is missing.
        OnboardingQuitButton(help: "Quit \(Constants.displayName) without granting access")

        Spacer(minLength: ThawSpacing.base)

        OnboardingContinueButton(title: "Continue", action: finish)
            .disabled(!requiredGranted)
    }

    private var autoFinishInputs: RecoveryAutoFinish.Inputs {
        let held = Self.finishIsHeld(permissions: permissions.allPermissions, dialogUp: SettingsURIApprovalGate.shared.isDialogUp)
        return RecoveryAutoFinish.Inputs(granted: requiredGranted, held: held)
    }

    private func finish() {
        guard Self.prepareToContinue(permissions) else { return }
        onContinue()
    }
}

/// Permissions as rows in one rounded group, as a grouped form draws them.
private struct PermissionList: View {
    let permissions: [Permission]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(permissions.enumerated()), id: \.element.id) { index, permission in
                if index > 0 {
                    Divider()
                        .padding(.leading, ThawSpacing.inset + 24 + ThawSpacing.inset)
                }
                PermissionRow(permission: permission)
            }
        }
        .onboardingCard()
    }
}

/// A permission's name, what it is for, and its Grant Access button or granted mark.
private struct PermissionRow: View {
    let permission: Permission

    /// True once the permission is granted while this row is on screen, so the mark bounces only then.
    @State private var grantedWhileShown = false

    var body: some View {
        HStack(spacing: ThawSpacing.inset) {
            Image(systemName: permission.iconName)
                .font(ThawType.sidebarSymbol)
                .foregroundStyle(permission.iconColor)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                Text(permission.title)
                    .font(ThawType.label)
                Text(permission.rowSubtitle(grantedWhileShown: grantedWhileShown))
                    .font(ThawType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if permission.waitsAfterDecline {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Waiting for access"))
                    .transition(.opacity)
            }

            VStack(alignment: .trailing, spacing: ThawSpacing.compact) {
                if permission.offersChoosingFileAgain {
                    Button("Choose File…", action: permission.performRequest)
                        .accessibilityLabel(Text("Choose a file for \(permission.title)"))
                        .transition(.opacity)
                }
                control
            }
            .buttonStyle(.settingsGlass)
            .fixedSize()
        }
        .padding(.horizontal, ThawSpacing.inset)
        .padding(.vertical, ThawSpacing.row)
        .accessibilityElement(children: .contain)
        .thawAnimation(ThawMotion.settle, value: permission.awaitingPromptAnswer)
        .thawAnimation(ThawMotion.settle, value: permission.offersChoosingFileAgain)
        .thawAnimation(ThawMotion.settle, value: permission.waitsAfterDecline)
        .onChange(of: permission.hasPermission) { _, granted in
            grantedWhileShown = granted
        }
    }

    /// Hidden rather than removed while waiting, so the row keeps its width and the granted bounce still fires.
    private var control: some View {
        let waiting = permission.awaitingPromptAnswer
        return PermissionStatusControl(permission: permission)
            .accessibilityLabel(Text(permission.statusLabel))
            .modifier(GrantedBounce(justGranted: grantedWhileShown))
            .opacity(waiting ? 0 : 1)
            .allowsHitTesting(!waiting)
            .accessibilityHidden(waiting)
            .overlay(alignment: .trailing) {
                if waiting {
                    HStack(spacing: ThawSpacing.compact) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting…")
                            .font(ThawType.caption)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("Waiting for \(permission.title)"))
                    .transition(.opacity)
                }
            }
    }
}

// MARK: - Row copy

extension Permission {
    /// VoiceOver's list of buttons otherwise has several identical Grant Access entries.
    var statusLabel: LocalizedStringResource {
        if hasPermission { return "\(title) granted" }
        if wasDeclined, hasSettingsPane { return "Open System Settings for \(title)" }
        return "Grant access for \(title)"
    }

    /// After a declined file panel the request control opens System Settings, so the row keeps the panel too.
    var offersChoosingFileAgain: Bool {
        requestOpensFilePanel && wasDeclined && hasSettingsPane && !hasPermission
    }

    /// A declined prompt sends the person to System Settings, so the row keeps waiting beside Open System Settings.
    /// A dismissed file panel is a plain no, and the row offers the file again instead.
    var waitsAfterDecline: Bool {
        requestState == .declined(waiting: true) && hasSettingsPane && !offersChoosingFileAgain
    }

    /// The line under the row's title: what to turn on after a decline, or the relaunch note for a file granted here.
    func rowSubtitle(grantedWhileShown: Bool) -> String {
        if hasPermission {
            guard grantedWhileShown, requestOpensFilePanel else { return summary }
            return String(localized: "You may need to quit and reopen \(Constants.displayName) before it takes effect.")
        }
        return wasDeclined ? declinedHint ?? summary : summary
    }
}

#if DEBUG
    /// The access step and the recovery screen, on sample permissions.
    private struct PermissionsPreview: View {
        let mode: ThawPermissionsView.Mode
        @State var permissions: AppPermissions

        var body: some View {
            ThawPermissionsView(mode: mode, onContinue: { /* Preview only. */ })
                .environment(permissions)
                .onboardingPreviewFrame()
        }
    }

    #Preview("Access") {
        PermissionsPreview(mode: .onboarding, permissions: OnboardingPreview.permissions())
    }

    #Preview("Access, declined") {
        PermissionsPreview(mode: .onboarding, permissions: OnboardingPreview.permissions(answer: .declines))
    }

    #Preview("Access, Accessibility granted") {
        PermissionsPreview(mode: .onboarding, permissions: OnboardingPreview.permissions(granted: [.accessibility]))
    }

    #Preview("Missing permissions") {
        PermissionsPreview(mode: .recovery, permissions: OnboardingPreview.permissions())
    }

    #Preview("Missing permissions, only optional ones") {
        PermissionsPreview(
            mode: .recovery,
            permissions: OnboardingPreview.permissions(granted: [.accessibility, .fullDiskAccess])
        )
    }
#endif
