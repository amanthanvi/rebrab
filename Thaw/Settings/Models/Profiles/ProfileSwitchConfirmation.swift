//
//  ProfileSwitchConfirmation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ThawModuleKit

/// The one confirmation a profile switch gets, whatever started it (PRF-022): a shortcut, the Shortcuts action, a
/// rebrab:// link (so a trigger), Search, the Rebrab menu, Rebrab Bar or the Swap bar, or an automatic switch by display,
/// Space or Focus. It names the profile on the HUD once the switch has finished applying.
///
/// None shows when:
/// - the setting is off (Profiles › Confirmation);
/// - the switch was made on the Profiles page, which already marks the active profile, or Settings is in front;
/// - it was the launch's own apply, or a reapply of the active profile;
/// - the apply failed, or a newer one overtook it (ProfileManager announces only a finished switch).
///
/// A switch the person starts can add the spacer notice when it removed a concealed assignment from the live record.
/// Shortcuts and URL applies show the named confirmation without the spacer notice. It never names a hidden item.
@MainActor
enum ProfileSwitchConfirmation {
    /// Tells the modules a switch has finished applying. Tests replace it.
    static var announce: @MainActor (ProfileSwitch) -> Void = { ProfileSwitchAnnouncer.post(.didApply, $0) }

    /// Shows the confirmation for a profile by this name. Tests replace it.
    static var present: @MainActor (_ profileName: String) -> Void = { name in
        RebrabHUD.show(symbol: "person.crop.rectangle.stack", text: "Profile “\(name)” applied")
    }

    static var presentWithSpacerNotice: @MainActor (_ profileName: String) -> Void = { name in
        let named = String(localized: "Profile “\(name)” applied")
        RebrabHUD.show(symbol: "person.crop.rectangle.stack", text: "\(named). \(SpacerAssignmentResolver.notice)")
    }

    /// URLs and Shortcuts actions can run unattended, so they use only the named confirmation.
    @TaskLocal static var externalRequest = false

    /// Whether Settings is in front: a Settings window of the app is key, or the frontmost app is another process of
    /// this app's bundle, which only the settings process is (the single-instance check keeps out a second copy).
    /// Tests replace it.
    static var isSettingsInFront: @MainActor () -> Bool = {
        // SwiftUI adds suffixes to window identifiers, so match the prefix.
        if NSApp?.keyWindow?.identifier?.rawValue.hasPrefix(ThawWindowIdentifier.settings.rawValue) == true {
            return true
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return front.processIdentifier != getpid() && front.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    /// Whether a finished switch confirms itself.
    nonisolated static func confirms(requested: Bool, isEnabled: Bool, settingsInFront: Bool) -> Bool {
        requested && isEnabled && !settingsInFront
    }

    /// Announces a finished switch to the modules, then confirms it unless something above says not to.
    /// requested is false for the Profiles page, the launch's apply and a reapply.
    /// triggerRequestID names a trigger's own request, so Triggers tells its committed event from a change you made.
    static func complete(
        _ result: ProfileApplyResult, event: ProfileSwitch, requested: Bool, spacersKeptVisible: Bool, triggerRequestID: String? = nil
    ) {
        if result.settings.wereApplied {
            ProfileSwitchAnnouncer.postCommittedActive(
                result.fullyApplied ? event : nil,
                attempted: event.profileID,
                triggerRequestID: triggerRequestID,
                maintenance: result.origin.isMaintenance
            )
        }
        guard result.fullyApplied else { return }
        switchFinished(event, requested: requested, spacersKeptVisible: spacersKeptVisible)
    }

    static func switchFinished(_ event: ProfileSwitch, requested: Bool, spacersKeptVisible: Bool = false) {
        announce(event)
        // A switch already applying when Zen began can finish, but its profile name stays private.
        if let epoch = event.triggerEpoch, !ProfileSwitchAnnouncer.acceptsTrigger(epoch) { return }
        guard confirmsNow(requested: requested) else { return }
        if spacersKeptVisible, !LayoutBackups.automatic, !externalRequest {
            presentWithSpacerNotice(event.profileName)
        } else {
            present(event.profileName)
        }
    }

    static func confirmsNow(requested: Bool) -> Bool {
        confirms(requested: requested, isEnabled: Defaults.bool(forKey: .confirmProfileSwitches), settingsInFront: isSettingsInFront())
    }
}

extension ProfileManager {
    /// Logs the apply's start and says whether it may confirm itself once it has finished: never while the launch's
    /// own apply is under way (ProfileLaunchGate.isLaunching).
    func applyStarting(_ profile: Profile, confirms: Bool) -> Bool {
        diagLog.debug("applyProfile entered: name=\(profile.name)")
        return confirms && !launchGate.isLaunching
    }
}
