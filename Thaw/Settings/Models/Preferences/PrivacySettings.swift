//
//  PrivacySettings.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Foundation
import Observation
import SwiftUI

/// Model for the Privacy page's settings: the apps allowed to change
/// settings through rebrab:// links, and what Thaw fetches over the network.
@MainActor
@Observable
final class PrivacySettings: SettingsURIHandling {
    // MARK: - Observable Properties

    /// "Let apps change settings" as the app last reported it (#414). Only the app writes the switch: the pane asks it
    /// to (`setSwitch`), and shows its answer. Search finds the row by this property.
    private(set) var isSettingsURIEnabled = false

    /// Whether the app has reported the switch yet. Until then the pane shows no switch value.
    private(set) var hasSwitchProjection = false

    var whitelistedApps: [WhitelistedApp] = []

    /// Retained for existing settings links. What’s New always uses the bundled release notes.
    var fetchReleaseNotes = Defaults.DefaultValue.fetchReleaseNotes {
        didSet {
            guard oldValue != fetchReleaseNotes else { return }
            Defaults.set(fetchReleaseNotes, forKey: .fetchReleaseNotes)
        }
    }

    /// Retained for existing settings links. What’s New opens on request from the menu or About.
    var showReleaseNotesAfterUpdate = Defaults.DefaultValue.showReleaseNotesAfterUpdate {
        didSet {
            guard oldValue != showReleaseNotesAfterUpdate else { return }
            Defaults.set(showReleaseNotesAfterUpdate, forKey: .showReleaseNotesAfterUpdate)
        }
    }

    // MARK: - Types

    /// How an approval is tied to a program (#159): its signing team, or for code without one that exact build.
    nonisolated enum Pin: Equatable, Hashable, Sendable {
        case team(String)
        case codeHash(String)
        /// No pin is stored, so no program matches the approval.
        case none
    }

    /// How the app installed under an approval's identifier compares with its pin. The name and icon a row shows are
    /// that app's, whatever the pin, so a row that names an app but is pinned to another program is marked.
    nonisolated enum InstalledCheck: Equatable, Sendable {
        case checking
        case matches
        /// An app is installed under the identifier, but it isn't the program the approval is pinned to.
        case differs
        case notInstalled
    }

    /// A line under a row's name.
    nonisolated enum RowNote: Hashable, Sendable {
        case pin(Pin)
        case differs
        case notInstalled
        case cannotBeApproved
    }

    /// Represents a whitelisted application.
    struct WhitelistedApp: Identifiable, Equatable {
        let bundleId: String
        let appName: String?
        let icon: NSImage?
        var pin: Pin = .none
        var installed: InstalledCheck = .checking

        var id: Data {
            Data(bundleId.utf8)
        }

        var displayName: String {
            appName ?? bundleId
        }

        /// A script host or proxy: its entry no longer counts, and a new one can't be made.
        var cannotBeApproved: Bool {
            SettingsURIApprovalGate.isUnapprovable(executableName: nil, signingIdentifier: bundleId)
        }

        static func == (lhs: WhitelistedApp, rhs: WhitelistedApp) -> Bool {
            lhs.id == rhs.id && lhs.pin == rhs.pin && lhs.installed == rhs.installed
        }
    }

    // MARK: - Private Properties

    @ObservationIgnored
    private var cancellables = Set<AnyCancellable>()

    /// The check of each row's pin against the installed apps, started by refreshWhitelist.
    @ObservationIgnored
    private(set) var installedCheck: Task<Void, Never>?

    /// How the installed apps are found and identified; a stand-in in a test.
    @ObservationIgnored
    var installedLookup = InstalledLookup.live

    @ObservationIgnored
    private var settingsURIChanges: AnyCancellable?

    @ObservationIgnored
    let isDetached: Bool

    @ObservationIgnored
    private let remote: () -> SettingsRemote?

    @ObservationIgnored
    private let editInApp: @MainActor (ApprovalsSettingsLink.Edit) throws -> ApprovalsSettingsLink.Outcome

    @ObservationIgnored
    private(set) var adoptedSnapshotRevision: UInt64 = 0

    @ObservationIgnored
    lazy var approvalEdits = PrivacyApprovalsCoordinator(
        isDetached: isDetached,
        remote: remote,
        editInApp: editInApp,
        isListed: { [weak self] in self?.hasApproval($0) ?? true },
        install: { [weak self] in self?.adopt($0) }
    )

    // MARK: - Initialization

    init(
        isDetached: Bool = SettingsProcessApp.isRequested,
        remote: @escaping () -> SettingsRemote? = { .current },
        gate: SettingsURIApprovalGate = .shared,
        deputyGrants: SettingsURIDeputyGrants = .shared
    ) {
        self.isDetached = isDetached
        self.remote = remote
        editInApp = { try ApprovalsSettingsLink.editInApp($0, gate: gate, deputyGrants: deputyGrants) }
        guard !isDetached else { return }
        refreshWhitelist()

        SettingsURIHandler.settingsChangeNotificationCenter
            .publisher(for: .settingsURIWhitelistDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshWhitelist()
            }
            .store(in: &cancellables)
    }

    func performSetup() {
        loadInitialState()
        settingsURIChanges = subscribeToSettingsURIChanges()
    }

    /// Refreshes legacy note preferences from defaults. The link switch comes from the app (`adopt`).
    func loadInitialState() {
        Defaults.ifPresent(key: .fetchReleaseNotes, assign: &fetchReleaseNotes)
        Defaults.ifPresent(key: .showReleaseNotesAfterUpdate, assign: &showReleaseNotesAfterUpdate)
    }

    /// The rebrab:// keys of this page's Bool settings.
    private static let uriBoolKeys: [String: ReferenceWritableKeyPath<PrivacySettings, Bool>] = [
        "fetchReleaseNotes": \.fetchReleaseNotes,
        "showReleaseNotesAfterUpdate": \.showReleaseNotesAfterUpdate,
    ]

    /// Applies a rebrab:// settings change for one of this page's keys.
    func handleExternalSettingsChange(_ notification: Notification) {
        applySettingsURIChange(notification, bools: Self.uriBoolKeys)
    }

    // MARK: - Whitelist Management

    /// Refreshes the whitelist from UserDefaults and updates app info, then checks each row's pin against the app
    /// installed under its identifier.
    func refreshWhitelist() {
        guard !isDetached else { return }
        adopt(ApprovalsSettingsLink.appSnapshot())
    }

    /// Asks the app to turn "Let apps change settings" on or off. The switch shows the app's answer.
    func setSwitch(_ on: Bool) {
        approvalEdits.submit(.setSwitch(on: on))
    }

    private func adopt(_ snapshot: ApprovalsSettingsLink.Snapshot) {
        isSettingsURIEnabled = snapshot.isEnabled
        hasSwitchProjection = true
        adoptedSnapshotRevision += 1
        let revision = adoptedSnapshotRevision
        // Rows with identical bytes show once; two spellings Swift calls equal both show, each removable (#416).
        var seen = Set<Data>()
        let rows = snapshot.rows.filter { seen.insert(Data($0.bundleID.utf8)).inserted }
        whitelistedApps = rows.map { row in
            let pin: Pin = switch row.pin {
            case let .team(team): .team(team)
            case let .codeHash(hash): .codeHash(hash)
            case nil: .none
            }
            return WhitelistedApp(
                bundleId: row.bundleID,
                appName: SettingsURIHandler.getAppName(for: row.bundleID),
                icon: SettingsURIHandler.getAppIcon(for: row.bundleID),
                pin: pin
            )
        }.sorted { lhs, rhs in
            // Unknown app names fall back to bundle IDs for sorting.
            let lhsName = lhs.appName?.lowercased() ?? lhs.bundleId.lowercased()
            let rhsName = rhs.appName?.lowercased() ?? rhs.bundleId.lowercased()
            return lhsName < rhsName
        }
        installedCheck?.cancel()
        installedCheck = rows.isEmpty ? nil : Task { [weak self] in await self?.checkInstalledApps(revision: revision) }
    }

    func hasApproval(_ id: Data) -> Bool {
        whitelistedApps.contains { $0.id == id }
    }

    /// The lines under a row's name: how its approval is pinned, whether the app installed under its identifier is
    /// another program, and whether it can't be approved at all.
    static func notes(for app: WhitelistedApp) -> [RowNote] {
        var notes: [RowNote] = [.pin(app.pin)]
        switch app.installed {
        case .differs: notes.append(.differs)
        case .notInstalled: notes.append(.notInstalled)
        case .checking, .matches: break
        }
        if app.cannotBeApproved {
            notes.append(.cannotBeApproved)
        }
        return notes
    }

    /// Allows the app at url, pinned to the team or code hash in its own signature, the way an approval
    /// from the prompt is. Returns false when its signature doesn't name bundleID, since no request
    /// could then match the grant.
    @discardableResult
    func addToWhitelist(
        appAt url: URL,
        bundleID: String,
        identify: (URL) -> SettingsURISender? = SettingsURISender.identify(appAt:)
    ) -> Bool {
        guard let identity = identify(url), identity.bundleIdentifier == bundleID else {
            approvalEdits.showError(ApprovalsSettingsLink.EditError.invalid.localizedDescription)
            return false
        }
        return addSelectedIdentity(identity)
    }

    func removeFromWhitelist(bundleId: String) {
        approvalEdits.submit(.remove(bundleID: bundleId))
    }

    private func addSelectedIdentity(_ identity: SettingsURISender) -> Bool {
        let signingID = identity.signingIdentifier ?? identity.bundleIdentifier
        if Self.cannotBeApproved(identity) || SettingsURIApprovalGate.isUnapprovable(
            executableName: nil, signingIdentifier: identity.bundleIdentifier, isAppBundle: true
        ) {
            approvalEdits.showError(ApprovalsSettingsLink.EditError.unapprovable.localizedDescription)
            return false
        }
        guard let pin = identity.teamIdentifier.map(ApprovalsSettingsLink.Pin.team)
            ?? identity.codeHash.map(ApprovalsSettingsLink.Pin.codeHash) else {
            approvalEdits.showError(ApprovalsSettingsLink.EditError.invalid.localizedDescription)
            return false
        }
        return approvalEdits.submit(.add(bundleID: identity.bundleIdentifier, signingID: signingID, pin: pin))
    }

    /// Whether an app can't be approved, judged as the request is: by its signing identifier, as an app bundle.
    static func cannotBeApproved(_ identity: SettingsURISender) -> Bool {
        SettingsURIApprovalGate.isUnapprovable(executableName: nil, signingIdentifier: identity.signingIdentifier ?? identity.bundleIdentifier, isAppBundle: true)
    }

    /// Attempts to add the currently running app to the whitelist (for testing).
    func addCurrentApp(identify: (URL) -> SettingsURISender? = SettingsURISender.identify(appAt:)) {
        guard let bundleId = Bundle.main.bundleIdentifier else { return }
        addToWhitelist(appAt: Bundle.main.bundleURL, bundleID: bundleId, identify: identify)
    }

    /// What picking an app in the allowed-apps chooser does.
    nonisolated enum AllowedAppChoice: Equatable {
        case add(String)
        case alreadyAllowed(String)
        case noBundleID
    }

    static nonisolated func choice(forBundleID bundleID: String?, allowed: [String]) -> AllowedAppChoice {
        guard let bundleID, !bundleID.isEmpty,
              bundleID == bundleID.trimmingCharacters(in: .whitespacesAndNewlines) else { return .noBundleID }
        return allowed.contains(bundleID) ? .alreadyAllowed(bundleID) : .add(bundleID)
    }
}

nonisolated extension PrivacySettings.RowNote {
    /// What the row says. A team identifier is read from preferences any program running as the user can write, so it is
    /// cleaned as a sender's own text is.
    var text: String {
        switch self {
        case let .pin(.team(team)): String(localized: "Signed by team \(SenderText.identifier(team, limit: 20))")
        case .pin(.codeHash): String(localized: "This build only (code hash)")
        case .pin(.none): String(localized: "Not tied to a program, so it never matches")
        case .differs: String(localized: "Not the app installed with this identifier")
        case .notInstalled: String(localized: "No app with this identifier is installed")
        case .cannotBeApproved: String(localized: "Script hosts and pass-through tools can’t be approved")
        }
    }

    /// Whether the line is a warning: the row names an app its approval isn't pinned to.
    var isWarning: Bool {
        self == .differs
    }
}

extension PrivacySettings {
    /// Where the app with an approved identifier is installed (nil when none is), and the identity in that app's valid
    /// signature (nil when it has none).
    nonisolated struct InstalledLookup: Sendable {
        var locate: @Sendable (String) -> URL?
        var identify: @Sendable (URL) -> SettingsURISender?

        static let live = InstalledLookup(
            locate: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
            identify: { SettingsURISender.identify(appAt: $0) }
        )

        // Security.framework may synchronously wait on its own dispatch group. Keep it
        // off Swift's cooperative executor. A newer snapshot can pass one slow check.
        private static let signatureQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.qualityOfService = .utility
            queue.maxConcurrentOperationCount = 2
            return queue
        }()

        func check(_ bundleId: String, pin: Pin) async -> InstalledCheck {
            await withCheckedContinuation { continuation in
                Self.signatureQueue.addOperation {
                    let app = locate(bundleId).map { InstalledApp(identity: identify($0)) }
                    continuation.resume(returning: PrivacySettings.installedCheck(app, pin: pin))
                }
            }
        }
    }

    /// Compares each row's pin with the app installed under its identifier, as isPinMismatch compares a sender
    /// (`SettingsURIHandler.differsFromGrant`). The apps are found and their signatures validated off the main actor:
    /// validating reads the whole app, which takes a while for a large one.
    private func checkInstalledApps(revision: UInt64) async {
        let lookup = installedLookup
        let pins = whitelistedApps.map { ($0.bundleId, $0.pin) }
        var checks: [(String, InstalledCheck)] = []
        for (bundleId, pin) in pins {
            guard !Task.isCancelled else { return }
            let check = await lookup.check(bundleId, pin: pin)
            checks.append((bundleId, check))
        }
        guard !Task.isCancelled else { return }
        applyInstalledChecks(checks, revision: revision)
    }

    func applyInstalledChecks(_ checks: [(String, InstalledCheck)], revision: UInt64) {
        guard adoptedSnapshotRevision == revision else { return }
        for (bundleId, check) in checks {
            guard let index = whitelistedApps.firstIndex(where: { $0.bundleId.utf8.elementsEqual(bundleId.utf8) }) else { continue }
            whitelistedApps[index].installed = check
        }
    }

    /// An app found under an identifier, and the identity in its valid signature (nil when it has none).
    private nonisolated struct InstalledApp: Sendable {
        let identity: SettingsURISender?
    }

    private nonisolated static func installedCheck(_ app: InstalledApp?, pin: Pin) -> InstalledCheck {
        guard let app else { return .notInstalled }
        // An app with no valid signature can't be the program any pin names.
        guard let identity = app.identity else { return .differs }
        let matches = switch pin {
        case let .team(team): ApprovalsSettingsLink.Pin.team(team).matches(identity)
        case let .codeHash(hash): ApprovalsSettingsLink.Pin.codeHash(hash).matches(identity)
        case .none: false
        }
        return matches ? .matches : .differs
    }
}
