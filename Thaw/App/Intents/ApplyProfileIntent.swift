//
//  ApplyProfileIntent.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

// Reuse the Focus filter's ProfileEntity and ProfileEntityQuery so profile names and manifest reads stay shared.
// Unlike hotkeys, intents carry a profile ID; call ProfileManager directly to share the settings pane's hooks, spacing, and layout path.

import AppIntents
import AppKit
import ThawUI

/// Failure modes worth naming to the user. Anything else (a corrupt profile
/// file, a disk error) surfaces as the underlying ProfileManager error.
enum ThawIntentError: Swift.Error, CustomLocalizedStringResourceConvertible {
    /// Thaw is not running, or is still coming up, so there is no app state.
    case appNotReady
    /// The entity identifier is not a UUID, possibly from a stale shortcut.
    case profileNotFound
    /// Profiles are turned off on the Profiles page.
    case profilesOff
    /// The section controller can't hide items, so nothing is hidden to reveal or conceal.
    case hidingUnavailable
    /// Rebrab isn't trusted for Accessibility, so it can't list the menu bar's items or open one (ONB-016).
    case accessibilityOff
    /// Rebrab hasn't published a read of the menu bar yet, so a list would be empty for the wrong reason (SET-021).
    case menuBarNotReadYet
    /// Reading the items needs the person's yes at the Mac, and there was none: denied, unanswered, nobody at the
    /// console, or too soon after another dialog (SET-021, `IntentDeputy`).
    case allowAtTheMac
    /// No live, actionable menu bar item has that identifier.
    case itemUnavailable
    /// Positive item identity could not be verified without risking a sibling.
    case itemIdentityUnverified
    /// The item was found, but no activation method succeeded or authorization ended.
    case itemActivationFailed
    /// Zen Mode is on, and this would show or list hidden items (MB-REV-016).
    case zenModeIsOn

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .appNotReady:
            "Rebrab isn't running yet. Open Rebrab and try again."
        case .profileNotFound:
            "That menu bar profile no longer exists."
        case .profilesOff:
            "Profiles are off. Turn them on in Rebrab's Settings › Modules."
        case .hidingUnavailable:
            "Rebrab can't hide or show menu bar items right now. Its Layout settings say why."
        case .accessibilityOff:
            "Rebrab can't see the menu bar's items without Accessibility. Turn it on in System Settings › Privacy & Security › Accessibility."
        case .menuBarNotReadYet:
            "Rebrab is still reading the menu bar. Try again in a moment."
        case .allowAtTheMac:
            "Rebrab needs you to allow this at the Mac, then run the shortcut again."
        case .itemUnavailable:
            "That menu bar item isn't available right now."
        case .itemIdentityUnverified:
            "Rebrab couldn't confirm which menu bar item to open. Try again in a moment."
        case .itemActivationFailed:
            "Rebrab couldn't open that menu bar item."
        case .zenModeIsOn:
            "Zen Mode is on, so Rebrab shows no hidden items. Turn Zen Mode off, then run the shortcut again."
        }
    }

    /// Throws accessibilityOff unless Rebrab is trusted for Accessibility now: a live read that never prompts. An action
    /// that lists or opens items calls it, so it answers why instead of listing what the cache held before.
    /// Throws zenModeIsOn when Zen Mode refuses intent now, because it would show or list something (MB-REV-016).
    @MainActor
    static func refuseDuringZen(_ intent: ZenIntent, wouldOpen: Bool, appState: AppState) throws {
        if ZenTriggerRefusal.refusesNow(.intent(intent), wouldOpen: wouldOpen, appState: appState) { throw ThawIntentError.zenModeIsOn }
    }

    /// Throws hidingUnavailable when Rebrab can't hide or show items now.
    @MainActor
    static func requireHiding(_ appState: AppState) throws {
        guard appState.menuBarManager.sectionController.isHidingAvailable else { throw ThawIntentError.hidingUnavailable }
    }

    static func requireAccessibility() throws {
        guard trustOverride ?? AXHelpers.isProcessTrusted() else { throw ThawIntentError.accessibilityOff }
    }

    /// Tests: the trust read requireAccessibility() uses instead of the system's.
    @TaskLocal static var trustOverride: Bool?
}

/// Awaits the profile's layout task so the next Shortcuts action does not run while items are moving.
struct ApplyProfileIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    // AppIntent reflects these mutable static properties off-actor; set them once and never reassign.
    static nonisolated(unsafe) var title: LocalizedStringResource = "Apply Menu Bar Profile"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Apply a saved Rebrab menu bar profile, restoring its layout and settings.",
        categoryName: "Profiles"
    )

    @Parameter(title: "Profile")
    var profile: ProfileEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Apply \(\.$profile)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let appState = thawAppState() else {
            throw ThawIntentError.appNotReady
        }
        guard appState.profilesFeature.isOn else {
            throw ThawIntentError.profilesOff
        }
        guard let profileID = UUID(uuidString: profile.id) else {
            throw ThawIntentError.profileNotFound
        }

        let applied = try await Self.applyProfile(id: profileID, to: appState)
        if let notice = applied.result.notice {
            switch applied.result.layout {
            case .refused, .failed, .interrupted, .superseded:
                throw ProfileApplyReportedError(explanation: notice)
            case .notRequested, .applied, .unverified:
                return .result(dialog: IntentDialog("\(notice)"))
            }
        }
        return .result(dialog: IntentDialog("Applied \(applied.profile.name)."))
    }

    @MainActor
    static func applyProfile(id: UUID, to appState: AppState) async throws -> (profile: Profile, result: ProfileApplyResult) {
        try await appState.profileManager.applyExternalProfileAwaitingLayout(id: id, to: appState, origin: .manual(.shortcuts))
    }
}
