//
//  CallbackRecipient.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import ThawModuleKit

/// The app a rebrab:// response may be opened with. Any app can register a URL scheme and
/// claim a bundle ID, so the scheme's handler must carry the sender's own signature.
nonisolated enum CallbackRecipient {
    /// Who answers a request: the copy that sent it, or the scheme's handler.
    enum Answer: Equatable {
        /// The sender's own copy, which declares the scheme and is still running.
        case sendingCopy(URL)
        /// The sender declares the scheme but has gone. Nothing is opened: LaunchServices' pick could start
        /// another copy with the same bundle ID.
        case senderGone
        /// The sender doesn't declare the scheme, so its registered handler answers, after the signature check.
        case handler
    }

    /// Whom to answer. The sender's bundle and schemes come from the code that was validated when its event
    /// arrived, and its PID from the audit token that authenticated it.
    ///
    /// The sender can quit between this check and the open that follows. Then LaunchServices starts the
    /// app at the sender's own bundle again: the copy that asked, never another with its bundle ID.
    static func answer(for url: URL, sender: SettingsURISender, isRunning: (pid_t, URL) -> Bool) -> Answer {
        let address = sender.replyAddress
        guard let bundle = address.bundleURL, let scheme = url.scheme,
              address.urlSchemes.contains(where: { $0.caseInsensitiveCompare(scheme) == .orderedSame })
        else { return .handler }
        guard let pid = address.processIdentifier, isRunning(pid, bundle) else { return .senderGone }
        return .sendingCopy(bundle)
    }

    /// Whether the process with that PID still runs from that bundle.
    static func isRunning(processIdentifier pid: pid_t, from bundle: URL) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, let url = app.bundleURL else { return false }
        return ModuleHostAddress.samePlace(url, bundle)
    }

    /// How strictly a callback URL must bind to the sending process.
    enum DeliveryPolicy: Equatable, Sendable {
        /// Approved routes: live sending copy if it declares the scheme, else registered handler matching sender's signature.
        case sendingCopyOrSignedHandler
        /// Public version read: live verified sending copy declaring the custom scheme in its signed Info.plist only.
        case sendingCopyOnly
    }

    /// The app to answer with: the sending copy itself when it declares url's scheme, or nothing once it has
    /// gone; otherwise, when `policy == .sendingCopyOrSignedHandler`, the handler of url when its signature
    /// names sender (same bundle ID, and same team or, for code without one, same code hash).
    static func application(
        for url: URL,
        sender: SettingsURISender,
        policy: DeliveryPolicy = .sendingCopyOrSignedHandler,
        handler: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
        identify: (URL) -> SettingsURISender? = { SettingsURISender.identify(appAt: $0) },
        isRunning: (pid_t, URL) -> Bool = CallbackRecipient.isRunning(processIdentifier:from:)
    ) -> URL? {
        switch answer(for: url, sender: sender, isRunning: isRunning) {
        case let .sendingCopy(bundle): return bundle
        case .senderGone: return nil
        case .handler:
            guard policy == .sendingCopyOrSignedHandler else { return nil }
        }
        guard let app = handler(url), let identity = identify(app), identity.bundleIdentifier.caseInsensitiveCompare(sender.bundleIdentifier) == .orderedSame, identity.matchesGrant(storedTeamIdentifier: sender.teamIdentifier, storedCodeHash: sender.codeHash)
        else {
            return nil
        }
        return app
    }

    /// Opens url with the verified sender's own app. Returns false when the sender's app can't be confirmed.
    /// Tests pass the lookups and the launch; launch gets the app, or nil when nothing handles the URL (it
    /// then opens nothing and reports false), and the configuration, which never brings it to the front.
    static func open(
        _ url: URL,
        answering sender: SettingsURISender,
        policy: DeliveryPolicy = .sendingCopyOrSignedHandler,
        handler: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
        identify: (URL) -> SettingsURISender? = { SettingsURISender.identify(appAt: $0) },
        isRunning: (pid_t, URL) -> Bool = CallbackRecipient.isRunning(processIdentifier:from:),
        launch: (URL, URL?, NSWorkspace.OpenConfiguration) -> Bool = CallbackRecipient.launch(_:with:configuration:)
    ) -> Bool {
        guard let app = application(for: url, sender: sender, policy: policy, handler: handler, identify: identify, isRunning: isRunning) else { return false }
        return launch(url, app, replyConfiguration())
    }

    /// Opens url with app, or reports false when nothing handles it.
    static func launch(_ url: URL, with app: URL?, configuration: NSWorkspace.OpenConfiguration) -> Bool {
        guard let app else { return false }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
        return true
    }

    /// An answer goes in the background: bringing a module forward would change which app is in front,
    /// which a trigger may be watching.
    static func replyConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return configuration
    }
}
