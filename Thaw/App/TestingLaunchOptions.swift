//
//  TestingLaunchOptions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying

/// Launch arguments that exist only in Debug builds, so a Mac without Rebrab Dev's
/// Accessibility grant, such as a CI runner, can still run the app past onboarding.
///
/// Release builds compile every option to false.
nonisolated enum TestingLaunchOptions {
    /// The argument that starts the app past onboarding.
    static let skipOnboardingArgument = "-RebrabSkipOnboardingForTesting"

    /// Whether this launch skips onboarding and runs the full bootstrap as if the required
    /// grants were there; calls that need Accessibility fail when it isn't granted.
    ///
    /// Passed as `-RebrabSkipOnboardingForTesting YES`.
    static var skipsOnboarding: Bool {
        #if DEBUG
            isRequested(skipOnboardingArgument, in: ProcessInfo.processInfo.arguments)
        #else
            false
        #endif
    }

    #if DEBUG
        /// The `bundleId` query item of a rebrab:// URL, which Debug builds accept as the sender
        /// when sender detection fails, for testing with `open` from Terminal.
        static func manualSenderBundleIdentifier(in url: URL) -> String? {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let bundleId = components.queryItems?.first(where: { $0.name == "bundleId" })?.value,
                  !bundleId.isEmpty
            else {
                return nil
            }
            return bundleId
        }
    #endif

    /// The testing arguments a restart passes to the new copy, so it runs with the same safety rail
    /// (`-RebrabTestingWriteScope`, read only from the arguments) and skips onboarding as this copy did.
    /// The rest, such as a crash on start, aren't passed on. Release builds pass nothing.
    static func restartArguments(from arguments: [String]) -> [String] {
        #if DEBUG
            [TestingWriteScope.argument, skipOnboardingArgument].flatMap { name in
                value(after: name, in: arguments).map { [name, $0] } ?? []
            }
        #else
            []
        #endif
    }

    /// The testing arguments the app was given that the settings process, the same executable, gets too: its captures are
    /// refused and its writes kept to the fixtures as the app's are. Release builds pass nothing.
    static func settingsChildArguments(from arguments: [String]) -> [String] {
        #if DEBUG
            let refusal = isRequested(noItemCaptureArgument, in: arguments) ? [noItemCaptureArgument, "YES"] : []
            let scope = value(after: TestingWriteScope.argument, in: arguments).map { [TestingWriteScope.argument, $0] } ?? []
            return refusal + scope
        #else
            []
        #endif
    }

    /// `-RebrabNotchCrashOnStart <module>`: the notch suite crashes as it starts that
    /// module, after writing its safe-mode marker, to test safe mode.
    static var notchCrashModule: String? {
        #if DEBUG
            value(after: "-RebrabNotchCrashOnStart", in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// `-RebrabNotchDemoActivity <module>`: that module shows a demo activity in the
    /// notch's right ear once it starts, to test the compact Island.
    static var notchDemoActivityModule: String? {
        #if DEBUG
            value(after: "-RebrabNotchDemoActivity", in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// `-RebrabNotchOpenTray <module>`: the notch's tray opens, deliberately, once that module
    /// starts, so its page can be checked without a pointer.
    static var notchOpenTrayModule: String? {
        #if DEBUG
            value(after: "-RebrabNotchOpenTray", in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// `-RebrabNotchPreviewOnStart <module>`: once that module starts, the Island shows its live
    /// activity's preview (NS-SURF-018) with no pointer, so the preview can be checked by AX.
    static var notchPreviewModule: String? {
        #if DEBUG
            value(after: "-RebrabNotchPreviewOnStart", in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// `-RebrabNotchTourOnStart YES`: the notch tour (NS-SURF-017) waits to start once the suite
    /// first starts this launch, seen or not, so its steps can be checked by AX.
    static var startsNotchTour: Bool {
        #if DEBUG
            isRequested("-RebrabNotchTourOnStart", in: ProcessInfo.processInfo.arguments)
        #else
            false
        #endif
    }

    /// `-RebrabNotchForceCapsule YES`: the notch suite treats a notched display as one without a
    /// notch and draws the Floating Capsule there, beside the notch, to test the capsule on a Mac
    /// with no external display.
    static var forcesNotchCapsule: Bool {
        #if DEBUG
            isRequested("-RebrabNotchForceCapsule", in: ProcessInfo.processInfo.arguments)
        #else
            false
        #endif
    }

    /// `-RebrabNowPlayingForceGiveUp YES`: Now Playing starts on its scripted route as if the
    /// adapter had given up, to test "player missing" and the scripted route.
    static var forcesNowPlayingGiveUp: Bool {
        #if DEBUG
            isRequested("-RebrabNowPlayingForceGiveUp", in: ProcessInfo.processInfo.arguments)
        #else
            false
        #endif
    }

    /// `-RebrabNowPlayingFixture playing|paused|alternating|rotating`: Now Playing starts on a fixture track with no player,
    /// adapter, audio or MediaRemote traffic, to check the ear and the visualizer (NS-MEDIA-007).
    static var nowPlayingFixture: NowPlayingFixture? {
        #if DEBUG
            value(after: "-RebrabNowPlayingFixture", in: ProcessInfo.processInfo.arguments).flatMap(NowPlayingFixture.init(rawValue:))
        #else
            nil
        #endif
    }

    /// `-RebrabShelfAddFile <path>`: the Shelf module puts that file on the shelf as it starts, to
    /// check the shelf without a drag.
    static var shelfLaunchFiles: [URL] {
        #if DEBUG
            value(after: "-RebrabShelfAddFile", in: ProcessInfo.processInfo.arguments)
                .flatMap { $0.isEmpty ? nil : [URL(fileURLWithPath: $0)] } ?? []
        #else
            []
        #endif
    }

    /// The argument that opens Settings on a pane at launch.
    static let openSettingsPaneArgument = "-RebrabOpenSettingsPane"

    /// `-RebrabOpenSettingsPane <pane>`, with `-RebrabSkipOnboardingForTesting YES`: Settings opens
    /// on that pane once the testing launch has run, so a live check reaches a pane without
    /// sending keys or a `rebrab://` link: Rebrab Dev registers that scheme as the release does,
    /// so another registered build could take the link. The pane
    /// is a name as Settings stores it, such as `Notch`; one Settings doesn't list opens nothing.
    @MainActor
    static var openSettingsPane: SettingsNavigationIdentifier? {
        #if DEBUG
            settingsPane(in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// The pane `-RebrabOpenSettingsPane` names in arguments, if Settings lists it.
    @MainActor
    static func settingsPane(in arguments: [String]) -> SettingsNavigationIdentifier? {
        guard let name = value(after: openSettingsPaneArgument, in: arguments),
              let pane = SettingsNavigationIdentifier(storedValue: name),
              SettingsSidebarPanes.all.contains(pane)
        else { return nil }
        return pane
    }

    /// The argument that opens Search at launch.
    static let openSearchArgument = "-RebrabOpenSearchOnStart"

    /// `-RebrabOpenSearchOnStart <query>`, with `-RebrabSkipOnboardingForTesting YES`: Search opens with the query typed
    /// in once the testing launch has run, and its first result is selected, so its item is outlined on the bar (QS-015)
    /// without keys, a pointer or a `rebrab://` link another registered build could take.
    static var openSearchQuery: String? {
        #if DEBUG
            searchQuery(in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// The query `-RebrabOpenSearchOnStart` gives in arguments: nil when it's missing, blank, or another flag.
    static func searchQuery(in arguments: [String]) -> String? {
        guard let query = value(after: openSearchArgument, in: arguments)?.trimmingCharacters(in: .whitespaces),
              !query.isEmpty, !query.hasPrefix("-")
        else { return nil }
        return query
    }

    /// The argument that runs the reveal-system-bar action a while after launch.
    static let revealSystemBarArgument = "-RebrabRevealSystemBarAfter"

    /// `-RebrabRevealSystemBarAfter <seconds>`, with `-RebrabSkipOnboardingForTesting YES`: that many seconds after the
    /// testing launch, Rebrab runs the action the reveal-system-bar hotkey runs (HK-012), so a live check can see it reveal
    /// an auto-hidden bar, such as a full-screen Space's, without a key chord: a synthetic one doesn't fire a Carbon hotkey.
    /// The reveal moves the pointer, as the hotkey's does.
    static var revealSystemBarDelay: Duration? {
        #if DEBUG
            revealDelay(in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// The whole seconds `-RebrabRevealSystemBarAfter` gives in arguments, 1 to 600, or nil.
    static func revealDelay(in arguments: [String]) -> Duration? {
        wholeSeconds(after: revealSystemBarArgument, in: arguments)
    }

    /// The argument that times the full-screen check a while after launch.
    static let measureFullScreenSignalArgument = "-RebrabMeasureFullScreenSignalAfter"

    /// `-RebrabMeasureFullScreenSignalAfter <seconds>`, with `-RebrabSkipOnboardingForTesting YES`: that many seconds after
    /// the testing launch, Rebrab times one cold and one cached drawn-bar check on the main display and logs them, then
    /// logs how many apps the full-screen check asked, and how many Accessibility messages it sent, over the next minute
    /// (FullScreenSpaceSignal). It reads only; nothing is written and no event is posted.
    static var measureFullScreenSignalDelay: Duration? {
        #if DEBUG
            wholeSeconds(after: measureFullScreenSignalArgument, in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// The argument that outlines one item on the bar at launch.
    static let spotlightItemArgument = "-RebrabSpotlightItem"
    /// How long the testing outline stays up before it is put out.
    static let spotlightHold: Duration = .seconds(20)

    /// `-RebrabSpotlightItem <identifier>`, with `-RebrabSkipOnboardingForTesting YES`: a few seconds after launch, the item
    /// with that identifier (`bundle:title`, as Layout names it) is outlined on the bar as hovering its Layout tile would
    /// (MB-LAY-010), for `spotlightHold`. A live check sees the outline without opening Layout, which captures item pictures.
    static var spotlightItemIdentifier: String? {
        #if DEBUG
            spotlightIdentifier(in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// The identifier `-RebrabSpotlightItem` names in arguments, trimmed; none for an empty value or another flag.
    static func spotlightIdentifier(in arguments: [String]) -> String? {
        guard let value = value(after: spotlightItemArgument, in: arguments)?.trimmingCharacters(in: .whitespaces),
              !value.isEmpty, !value.hasPrefix("-")
        else { return nil }
        return value
    }

    /// The argument that presses a concealed relaunch's ownerless snapshot once it's listed.
    static let pressOwnerlessArgument = "-RebrabPressOwnerlessOnStart"
    /// How long after launch the testing press waits for the ownerless snapshot to be listed.
    static let pressOwnerlessWait: Duration = .seconds(120)

    /// `-RebrabPressOwnerlessOnStart <identifier>`, with `-RebrabSkipOnboardingForTesting YES`: once the item with that
    /// identifier (`bundle:title`) is listed as an ownerless snapshot for a concealed relaunch (#231), Rebrab presses it as Search's
    /// click does (`activate(item:on:)`), within `pressOwnerlessWait` of launch. A live check sees the press present the app
    /// without opening Search or the Rebrab Bar, which capture item pictures.
    static var pressOwnerlessIdentifier: String? {
        #if DEBUG
            pressOwnerlessIdentifier(in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// The identifier `-RebrabPressOwnerlessOnStart` names in arguments, trimmed; none for an empty value or another flag.
    static func pressOwnerlessIdentifier(in arguments: [String]) -> String? {
        guard let value = value(after: pressOwnerlessArgument, in: arguments)?.trimmingCharacters(in: .whitespaces),
              !value.isEmpty, !value.hasPrefix("-")
        else { return nil }
        return value
    }

    /// The argument that refuses every screen capture.
    static let noItemCaptureArgument = "-RebrabNoItemCaptureForTesting"

    /// `-RebrabNoItemCaptureForTesting YES`: every screen capture is refused as if Screen Recording were missing
    /// (CaptureRefusal), so a live check can reveal items, which recaptures their pictures, without starting
    /// ScreenCaptureKit and the capture prompts it can raise. Item pictures fall back to app icons, as without the grant.
    static var refusesItemCapture: Bool {
        #if DEBUG
            isRequested(noItemCaptureArgument, in: ProcessInfo.processInfo.arguments)
        #else
            false
        #endif
    }

    /// The argument that saves the current setup as profiles at launch.
    static let seedProfilesArgument = "-RebrabSeedProfilesForTesting"

    /// `-RebrabSeedProfilesForTesting "<name>,<name>"`, with `-RebrabSkipOnboardingForTesting YES`: once the first items are
    /// listed, Rebrab saves its current setup as a profile under each name, in order, as Create in Profiles does, so the last
    /// one is active. A live check of profile switches (PRF-014, TRG-037) then has profiles that change nothing when applied.
    /// It saves only into an empty profile list, never beside the user's own profiles. A later launch that finds exactly those
    /// profiles switches to the last one, since a relaunch starts with no profile active.
    static var seedProfileNames: [String] {
        #if DEBUG
            profileNames(in: ProcessInfo.processInfo.arguments)
        #else
            []
        #endif
    }

    /// What the seeding does with the profiles already saved: seed into an empty list, switch to the last name when exactly those
    /// names are saved (a later launch of the same check), and otherwise nothing, never beside the user's own profiles.
    enum SeedStep: Equatable {
        case seed, switchToLast, refuse
    }

    static func seedStep(saved: [String], names: [String]) -> SeedStep {
        if saved.isEmpty { return .seed }
        return saved.count == names.count && Set(saved) == Set(names) ? .switchToLast : .refuse
    }

    /// The names `-RebrabSeedProfilesForTesting` gives in arguments: comma-separated, trimmed, each once, at most 4.
    static func profileNames(in arguments: [String]) -> [String] {
        guard let text = value(after: seedProfilesArgument, in: arguments), !text.hasPrefix("-") else { return [] }
        var names: [String] = []
        for name in text.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty && !names.contains(name) {
            names.append(name)
        }
        return Array(names.prefix(4))
    }

    /// The arguments that run a Focus for testing.
    static let focusProfileArgument = "-RebrabFocusProfileForTesting"
    static let focusEndAfterArgument = "-RebrabFocusEndAfter"
    /// How long the testing Focus waits after the launch's own profile switch, and how long it lasts by default.
    static let focusStartDelay: Duration = .seconds(8)
    static let focusDefaultLength: Duration = .seconds(30)

    /// A Focus for testing: the name of the profile it asks for, and how long after it starts it ends.
    struct FocusForTesting: Equatable {
        let profileName: String
        let endAfter: Duration
    }

    /// `-RebrabFocusProfileForTesting "<profile name>"`, with `-RebrabSkipOnboardingForTesting YES` and optionally
    /// `-RebrabFocusEndAfter <seconds>`: after the launch's own profile switch, a Focus asking for that profile starts and
    /// then ends, through the code a real Focus filter runs (PRF-007), so a live check sees the profile from before come back.
    static var focusForTesting: FocusForTesting? {
        #if DEBUG
            focus(in: ProcessInfo.processInfo.arguments)
        #else
            nil
        #endif
    }

    /// The Focus `-RebrabFocusProfileForTesting` asks for in arguments: a trimmed name, not empty or another flag, ending
    /// after `-RebrabFocusEndAfter`'s whole seconds (1 to 600), else `focusDefaultLength`.
    static func focus(in arguments: [String]) -> FocusForTesting? {
        guard let name = value(after: focusProfileArgument, in: arguments)?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty, !name.hasPrefix("-")
        else { return nil }
        return FocusForTesting(profileName: name, endAfter: wholeSeconds(after: focusEndAfterArgument, in: arguments) ?? focusDefaultLength)
    }

    /// The whole seconds after flag in arguments, 1 to 600, or nil.
    static func wholeSeconds(after flag: String, in arguments: [String]) -> Duration? {
        guard let text = value(after: flag, in: arguments), let seconds = Int(text), (1 ... 600).contains(seconds)
        else { return nil }
        return .seconds(seconds)
    }

    /// The argument after flag, if there is one.
    static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        let valueIndex = arguments.index(after: index)
        guard valueIndex < arguments.endIndex else { return nil }
        return arguments[valueIndex]
    }

    /// Whether arguments hold the flag followed by a true value, the form the
    /// argument domain of UserDefaults accepts too.
    static func isRequested(_ flag: String, in arguments: [String]) -> Bool {
        guard let value = value(after: flag, in: arguments) else { return false }
        return ["yes", "true", "1"].contains(value.lowercased())
    }
}
