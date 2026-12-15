//
//  SettingsLink+Profiles.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// The Profiles page's share of the link. The app owns the profiles: it sends the list and runs
/// everything the page does, so only one process ever writes the profile files.
@MainActor
enum ProfilesLink {
    /// Sent by the app: the profile list.
    static let list = "profiles.list"
    /// Asked of the app: one ProfilePageAction, answered with a Performed.
    static let perform = "profiles.perform"
    /// Asked of the app: undo or redo the edit a Performed named, answered with whether the app still had it.
    static let undo = "profiles.undo"
    /// Asked of the app: import the file the settings process wrote into its handoff directory, answered with a Performed.
    static let importHandoff = "profiles.importHandoff"
    static let applyNotice = "profiles.applyNotice"
    static let dismissApplyNotice = "profiles.dismissApplyNotice"
    /// How long an apply is waited for. Restarting apps for spacing, the bar settling for up to a
    /// minute and the layout's moves can add up to about two minutes.
    static let applyPatience = Duration.seconds(180)
    /// The settings process's view of the app's handoff directory, opened once at startup (`SettingsLinkHandoffs.childDirectory`).
    static var currentHandoff: HandoffDirectory?

    /// What the app answers an action with.
    struct Performed: Codable {
        var outcome: ProfilePageOutcome
        /// The app's name for the step that undoes the action, when it kept one.
        var undo: UUID?
        /// An explicit refusal from the importer means no profile was written. A link error cannot promise that.
        var importRefusal: String?
        /// Keep this one preview failure typed so the page can wait for the first scan without matching translated text.
        var previewNotSteady: Bool?
    }

    struct NoticeStatus: Codable {
        let notice: ProfileApplyCoordinator.Notice?
    }

    static func app(_ appState: AppState) -> SettingsAppFeature {
        ProfilesAppLink(
            profileManager: appState.profileManager,
            handoff: { [weak appState] in
                appState?.settingsProcessHost.currentImportHandoff
            },
            performer: { [weak appState] in
                appState.map { ProfilePagePerformer(profileManager: $0.profileManager, appState: $0) }
            }
        ).feature
    }

    /// What the settings process does with what the app sends for the Profiles page.
    static func child(profiles: ProfileManager) -> SettingsChildFeature {
        SettingsChildFeature(statuses: [
            list: { payload in
                SettingsLinkPayload.decode([ProfileMetadata].self, from: payload).map(profiles.mirror)
            },
            applyNotice: { payload in
                guard let status = SettingsLinkPayload.decode(NoticeStatus.self, from: payload) else { return }
                profiles.applyCoordinator.mirrorNotice(status.notice)
            },
        ])
    }

    /// Has the app run action and returns what it left. Throws the app's words when it failed. An import's contents never
    /// go over the link: they are written to a file in the handoff directory, which the app reads while the request runs and
    /// which is gone when this returns, whatever happened (`withHandoffFile`, design r3 §6).
    static func run(_ action: ProfilePageAction, via remote: SettingsRemote, handoff: HandoffDirectory? = currentHandoff) async throws -> Performed {
        switch action {
        case let .importFile(contents):
            guard contents.count <= ProfileImportPolicy.maxBytes else { throw ProfileImportPolicy.ImportError.tooLarge }
            guard let handoff else { throw cantHandOver }
            let file = UUID()
            // Writing the file can fail (a full volume, a directory macOS cleared); the request itself throws only its own errors.
            do {
                return try await handoff.withHandoffFile(file, writing: contents) {
                    let reply: Performed
                    do {
                        reply = try await remote.request(importHandoff, ImportHandoff(file: file))
                    } catch SettingsRequestError.frameTooLarge {
                        // The outgoing request never left Settings.
                        throw SettingsRequestError.frameTooLarge
                    } catch {
                        // Even a failure frame can replace an oversized reply after the app wrote profiles.
                        // Keep the missing report distinct from a refusal so the sheet cannot replay the write.
                        return Performed(outcome: ProfilePageOutcome())
                    }
                    if let refusal = reply.importRefusal, reply.outcome.imported == nil {
                        throw ProfilePageFailure(message: refusal)
                    }
                    return reply
                }
            } catch is HandoffDirectory.Failure {
                throw cantHandOver
            }
        case .apply:
            return try await remote.request(perform, action, patience: applyPatience)
        default:
            let reply: Performed = try await remote.request(perform, action)
            if reply.previewNotSteady == true { throw ProfileCaptureError.barUnreadable(.notSteady) }
            return reply
        }
    }

    /// The settings process has no handoff directory, or couldn't write the file into it.
    private static var cantHandOver: ProfilePageFailure {
        ProfilePageFailure(message: String(localized: "Settings can't hand files to \(Constants.displayName). Close Settings and open it again."))
    }
}

/// What `profiles.importHandoff` carries: the name of the import file, never its contents or a path.
nonisolated private struct ImportHandoff: Codable {
    let file: UUID
}

extension ProfileManager {
    /// Shows the app's profile list in the settings process, which never writes the list itself.
    func mirror(_ list: [ProfileMetadata]) {
        if profiles != list {
            profiles = list
        }
    }
}

/// The Profiles page's share of the link in the app: it sends the list, runs what the settings
/// process asks, and keeps each edit's undo step so the settings process only has to name it.
@MainActor
final class ProfilesAppLink {
    private let profileManager: ProfileManager
    /// Nil once the app's state has gone, when there is nothing left to act on.
    private let performer: () -> ProfilePagePerformer?
    /// The handoff directory of the settings process now linked, nil when it has none. Read before the handler's first
    /// await, right after the host checked that the request came from that process (`isCurrentRequestEndpoint`).
    private let handoff: () -> HandoffDirectory?
    /// The step that undoes each edit or, once undone, that redoes it, by the name the answer gave it.
    private var undoSteps = [UUID: ProfileUndoStep]()

    init(
        profileManager: ProfileManager,
        handoff: @escaping () -> HandoffDirectory? = { nil },
        performer: @escaping () -> ProfilePagePerformer?
    ) {
        self.profileManager = profileManager
        self.handoff = handoff
        self.performer = performer
    }

    var feature: SettingsAppFeature {
        SettingsAppFeature(
            statuses: [
                ProfilesLink.list: { [profileManager] in SettingsLinkPayload.encode(profileManager.profiles) },
                ProfilesLink.applyNotice: { [profileManager] in
                    SettingsLinkPayload.encode(ProfilesLink.NoticeStatus(notice: profileManager.applyCoordinator.notice))
                },
            ],
            requests: [
                ProfilesLink.perform: { [self] in try await perform($0) },
                ProfilesLink.importHandoff: { [self] payload in
                    do {
                        return try importHandoff(payload)
                    } catch {
                        let refusal = ProfilesLink.Performed(outcome: ProfilePageOutcome(), importRefusal: error.localizedDescription)
                        return SettingsLinkPayload.encode(refusal) ?? Data()
                    }
                },
                ProfilesLink.undo: { [self] in try undo($0) },
                ProfilesLink.dismissApplyNotice: { [profileManager] payload in
                    guard let attempt = SettingsLinkPayload.decode(UUID.self, from: payload) else { throw SettingsRequestError.unreadable }
                    await profileManager.applyCoordinator.dismissNotice(for: attempt)
                    return SettingsLinkPayload.encode(true) ?? Data()
                },
            ],
            processEnded: { [self] in undoSteps = [:] }
        )
    }

    private func perform(_ payload: Data) async throws -> Data {
        guard let action = SettingsLinkPayload.decode(ProfilePageAction.self, from: payload), let performer = performer() else {
            throw SettingsRequestError.unreadable
        }
        // An import's contents come only through the handoff directory, never inline.
        if case .importFile = action { throw SettingsRequestError.unreadable }
        let done: ProfilePagePerformer.Done
        do {
            done = try performer.perform(action)
        } catch ProfileCaptureError.barUnreadable(.notSteady) {
            guard case .preview = action else { throw ProfileCaptureError.barUnreadable(.notSteady) }
            let pending = ProfilesLink.Performed(outcome: ProfilePageOutcome(), previewNotSteady: true)
            return SettingsLinkPayload.encode(pending) ?? Data()
        }
        var performed = ProfilesLink.Performed(outcome: done.outcome)
        if let step = done.undo {
            let name = UUID()
            undoSteps[name] = step
            performed.undo = name
        }
        // An apply answers once its layout has run, so the page's Apply buttons stay off until then.
        if let applying = done.applying {
            performed.outcome = await applying.value
        }
        return SettingsLinkPayload.encode(performed) ?? Data()
    }

    /// Reads the import file the settings process named, once (`readHandoffFile`, which takes only a private regular file
    /// within the cap and unlinks it before reading), and imports it. A refusal leaves the file for the child to remove.
    private func importHandoff(_ payload: Data) throws -> Data {
        guard let request = SettingsLinkPayload.decode(ImportHandoff.self, from: payload), let performer = performer() else {
            throw SettingsRequestError.unreadable
        }
        let contents: Data
        do throws(HandoffDirectory.Failure) {
            guard let directory = handoff() else { throw .missing }
            contents = try directory.readHandoffFile(request.file)
        } catch .tooLarge {
            throw ProfileImportPolicy.ImportError.tooLarge
        } catch {
            throw ProfilePageFailure(message: String(localized: "\(Constants.displayName) couldn't read the file to import. Try again."))
        }
        let done = try performer.perform(.importFile(contents))
        return SettingsLinkPayload.encode(ProfilesLink.Performed(outcome: done.outcome)) ?? Data()
    }

    private func undo(_ payload: Data) throws -> Data {
        // A step that failed is gone, so asking for it again changes nothing.
        let name = SettingsLinkPayload.decode(UUID.self, from: payload)
        guard let name, let step = undoSteps.removeValue(forKey: name) else { return SettingsLinkPayload.encode(false) ?? Data() }
        undoSteps[name] = try step.apply(to: profileManager)
        return SettingsLinkPayload.encode(true) ?? Data()
    }
}
