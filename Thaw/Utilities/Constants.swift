//
//  Constants.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawUI

/// App-specific constants for the main Thaw target.
/// System-framework paths shared with XPC targets live in SharedConstants.
nonisolated enum Constants {
    // swiftlint:disable force_unwrapping

    /// The version string in the app's bundle.
    static let versionString = Bundle.main.versionString!

    /// The build string in the app's bundle.
    static let buildString = Bundle.main.buildString!

    /// The commit the build was stamped with, or "unknown" outside git.
    static let commitString = Bundle.main.object(forInfoDictionaryKey: "GitCommitSHA") as? String ?? "unknown"

    /// Version, build, commit and macOS, one per line, for bug reports and
    /// the About pane's copy button, so both always say the same thing.
    static var buildDescription: String {
        """
        \(displayName) \(versionString) (\(buildString))
        Commit: \(commitString)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        """
    }

    /// The user-readable copyright string in the app's bundle.
    static let copyrightString = Bundle.main.copyrightString!

    /// The app's bundle identifier.
    static let bundleIdentifier = Bundle.main.bundleIdentifier!

    /// The URL scheme this build handles: `rebrab`, or `rebrab-test` for the unsigned test build, so
    /// links meant for the signed app never reach a test host.
    static let urlScheme = urlScheme(
        declaredIn: Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
        bundleIdentifier: bundleIdentifier
    )

    /// The first scheme the bundle declares. Without one, the scheme follows the bundle identifier, as
    /// the build settings give it, so a missing declaration never makes a test build answer `rebrab://`.
    nonisolated static func urlScheme(declaredIn types: [[String: Any]]?, bundleIdentifier: String) -> String {
        let declared = types?.compactMap { $0["CFBundleURLSchemes"] as? [String] }.flatMap(\.self).first
        return declared?.lowercased() ?? (bundleIdentifier == SingleInstanceRule.testBundleIdentifier ? "rebrab-test" : "rebrab")
    }

    /// The app's display name.
    static let displayName = Bundle.main.displayName

    // swiftlint:enable force_unwrapping

    /// The onboarding flow's own version, compared against
    /// Defaults.Key.onboardingVersion to decide whether a returning user is
    /// shown the tour again. Bumped by hand, not derived from versionString,
    /// which changes every patch and would replay the tour after each update.
    /// Upgraders from the original Thaw arrive with hasSeenOnboarding set and
    /// version 0, so version 2 welcomes them once.
    static let currentOnboardingVersion = 2

    /// Tuned values for the macOS 27 MenuBarAgent/assertion implementation.
    /// Keeping them together makes capture and overlay behavior auditable as a
    /// single operating-system compatibility policy.
    enum MenuBarTuning {
        static let imageCaptureObserverDebounceMilliseconds = 200
        /// Inner (leading) breathing room for the split trailing pill on
        /// macOS 27. The AX item frame starts the rounded cap flush with the
        /// glyph border, so without this the leftmost icons are clipped by the
        /// curve; it must clear the cap radius (~half the bar height).
        static let trailingPillLeadingInnerMargin: CGFloat = 7

        // MARK: Startup

        /// Longer settle for the menu bar hosting process (Control Center /
        /// MenuBarAgent and its BentoBox modules), which attach later than
        /// ordinary app status items.
        static let startupMenuBarHostSettleDelay: Duration = .milliseconds(500)
        /// Interval between startup settling polls.
        static let startupSettlingPollInterval: Duration = .milliseconds(500)

        // MARK: Thaw Bar (macOS 27)

        /// How long to wait after relaxing the visibility assertion for
        /// MenuBarAgent to recomposite a revealed item before clicking it.
        static let thawBarRevealSettle: Duration = .milliseconds(400)
        /// How long a revealed item may take, after the settle, to be drawn and to appear
        /// to Accessibility before it is pressed. On macOS 27.2 one took up to 0.8 s with the bar on screen.
        static let thawBarRevealAXWait: Duration = .milliseconds(1500)
        /// Grace after a click for the item's menu to open before the
        /// status-item glyph is re-concealed.
        static let thawBarPostClickSettle: Duration = .milliseconds(150)
        /// Short render settle after AX bounds stabilize but before the SCK
        /// screenshot, so MenuBarAgent finishes compositing the revealed glyph.
        /// Without this the crop captures a partially-rendered icon.
        static let layoutPrewarmRenderSettle: Duration = .milliseconds(200)
        /// How long revealed items may stay out while they settle for a capture. Each poll reads the whole bar,
        /// which takes seconds with many apps, so the limit is time, not a poll count.
        static let revealCaptureSettleBudget: Duration = .seconds(3)
        /// How long a capture waits, after the render settle, for revealed glyphs to stop changing.
        static let revealCapturePixelSettleBudget: Duration = .seconds(1)
        /// The longest a capture lease (#499) lets one batch's items show, past the settle, render and pixel budgets
        /// twice over. The batch's end, or any change to its host's grants, ends it sooner.
        static let revealCaptureLeaseCap: Duration = .seconds(15)
        /// Window after a native menu-bar visibility change during which Thaw
        /// defers its own mutations, letting the system settle the new layout
        /// before Thaw reorders or reveals items on top of it.
        static let nativeMenuBarMutationSettle: Duration = .milliseconds(900)

        /// How long a differing macOS 27 item signature must persist, unchanged,
        /// before the autonomous cache tick treats it as a real layout change.
        /// Enumeration flaps and the fast poll would otherwise confirm a flap on
        /// the second sighting and rewrite the layout, visibly reordering icons.
        static let signatureStabilityGrace: Duration = .seconds(3)

        /// Interval between polls while waiting for MenuBarAgent to relaunch and
        /// re-sort after a preferred-position write (batch reorder or single
        /// move). MenuBarAgent is a managed launch agent that relaunches within
        /// ~1-2 s, so the wait polls at this cadence rather than guessing a
        /// fixed delay.
        static let menuBarAgentResortPollInterval: Duration = .milliseconds(250)

        /// How long a nudged preferred-position write is given to move the bar
        /// before the wait gives up on it. MenuBarAgent
        /// silently drops most writes, and an honored write starts shifting the
        /// bar within a poll or two. Only the "bar never moved" case bails
        /// early; once it moves, the wait runs to the full deadline.
        static let menuBarAgentBarMovedProbeWindow: Duration = .milliseconds(700)

        // MARK: Show-on-hover retention

        /// Vertical slack, in points, kept below the menu bar bottom edge while
        /// a section is revealed via show-on-hover, so cursor tremor at the
        /// edge does not start a show, hide, show loop. Smaller than the Thaw
        /// Bar pad: dipping toward app content is more likely intentional.
        static let hoverRetentionPadding: CGFloat = 8
    }

    /// The relative luminance above which the menu bar is considered "bright"
    /// and the items drawn on it switch to dark content. Used for non-notched
    /// displays.
    ///
    /// This is ForegroundContrast.flipLuminance, the point where black
    /// starts contrasting more with the background than white does, and so the
    /// last place the switch can be made without handing one of the two sides
    /// a worse reading than it had to have.
    static let menuBarBrightnessThreshold = ForegroundContrast.flipLuminance

    /// The same threshold for notched displays.
    /// Matches the non-notched threshold to avoid biasing toward dark text on
    /// notched displays where the black notch area lowers the sampled average.
    static let notchedDisplayBrightnessThreshold = ForegroundContrast.flipLuminance

    // MARK: - App URLs (from Info.plist)

    /// Info.plist key used to configure the repository URL.
    static let repositoryURLInfoPlistKey = "ThawRepositoryURL"

    /// Info.plist key used to configure the executable URI for
    /// MenuBarItemSpacingManager shell commands.
    static let menuBarItemSpacingExecutableURIInfoPlistKey = "ThawMenuBarItemSpacingExecutableURI"

    /// The project's GitHub repository URL.
    static let repositoryURL: URL = requiredInfoPlistURL(repositoryURLInfoPlistKey)

    static let issuesURL = repositoryURL.appendingPathComponent("issues")
    static let releasesURL = repositoryURL.appendingPathComponent("releases")

    /// System Settings > Menu Bar.
    static let menuBarSystemSettingsURL = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")

    static let frequentIssuesURL = repositoryURL.appending(path: "blob/main/FREQUENT_ISSUES.md")

    /// The upstream projects Rebrab is a modified version of (GPL-3.0 §5).
    static let thawRepositoryURL = URL(string: "https://github.com/thaw-app/Thaw")!
    static let iceRepositoryURL = URL(string: "https://github.com/jordanbaird/Ice")!
    static let contributorsURL = repositoryURL.appending(path: "graphs/contributors")
    static let translatorsURL = repositoryURL.appending(path: "blob/main/CREDITS.md")

    /// The executable URL used by MenuBarItemSpacingManager.
    static let menuBarItemSpacingExecutableURL: URL = requiredInfoPlistURL(menuBarItemSpacingExecutableURIInfoPlistKey)

    // MARK: - Helpers

    /// Returns a required URL from the bundle's Info.plist.
    private static func requiredInfoPlistURL(_ key: String) -> URL {
        guard
            let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
            let url = URL(string: value),
            url.scheme != nil
        else {
            fatalError("Missing or invalid Info.plist URL for key: \(key)")
        }
        return url
    }

    /// The arrow character used in menu path descriptions (→).
    /// Extracted so translators see %@ instead of a unicode arrow.
    static let menuArrow = "\u{2192}"
}
