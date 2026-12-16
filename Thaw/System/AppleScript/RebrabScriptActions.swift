//
//  RebrabScriptActions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

enum RebrabScriptReply: Equatable {
    case nothing
    case identifiers([String])
    case text(String)
    case clicked(Bool)
    case failure(RebrabScriptError)

    static func json(_ value: some Encodable) throws -> Self {
        let data = try JSONEncoder().encode(value)
        guard let json = String(data: data, encoding: .utf8) else { throw RebrabScriptError.failed }
        return .text(json)
    }

    func write(to reply: NSAppleEventDescriptor) {
        guard reply.descriptorType != typeNull else { return }
        let value: NSAppleEventDescriptor
        switch self {
        case .nothing:
            return
        case let .failure(error):
            reply.setParam(NSAppleEventDescriptor(int32: error.code), forKeyword: keyErrorNumber)
            reply.setParam(NSAppleEventDescriptor(string: error.message), forKeyword: keyErrorString)
            return
        case let .identifiers(ids):
            value = .list()
            for (index, id) in ids.enumerated() {
                value.insert(NSAppleEventDescriptor(string: id), at: index + 1)
            }
        case let .text(json):
            value = NSAppleEventDescriptor(string: json)
        case let .clicked(observed):
            value = NSAppleEventDescriptor(boolean: observed)
        }
        reply.setParam(value, forKeyword: keyDirectObject)
    }
}

/// Uses the launcher's screened inventory, profile metadata and external profile apply. The other actions
/// have no callback URL. They deliver their result only through the original event's reply.
struct RebrabScriptActions {
    var launcher: SettingsURIHandler.LauncherEnvironment
    var engineReady: () -> Bool
    var hasReadItems: () -> Bool
    var section: (RebrabScriptCommand.SectionAction) async throws -> Void
    var search: (String) throws -> Void
    var settings: () -> Void
    var show: (String, DeputyAdmission) async throws -> Void
    var press: (String, RebrabScriptCommand.Click, DeputyAdmission) async -> MenuBarItemActivationOutcome

    var icon: (String) -> Data? = { bundle in
        guard let image = OverflowFallbackIcon.cachedAppIcon(forBundleIdentifier: bundle) else { return nil }
        return MenuBarItemIconChoices.pngData(for: image)
    }

    /// Checked both before raising an approval dialog and again where the request acts.
    func checkReadiness(_ command: RebrabScriptCommand) throws {
        guard !launcher.isHostQuitting() else { throw RebrabScriptError.notReady }
        guard command != .settings else { return }
        guard engineReady() else { throw RebrabScriptError.notReady }
        switch command {
        case .listProfiles, .applyProfile:
            guard launcher.profilesOn() else { throw RebrabScriptError.unavailable }
        case .listItems, .identifiers, .press, .showItem:
            guard launcher.hasAccessibilityPermission() else { throw RebrabScriptError.missingAccessibility }
            guard hasReadItems() else { throw RebrabScriptError.notReady }
        case .settings, .search, .section: break
        }
    }

    func run(
        _ command: RebrabScriptCommand, access: RebrabScriptAccess, admission: DeputyAdmission?
    ) async throws -> RebrabScriptReply {
        try access.validate(command, admission: admission)
        try checkReadiness(command)
        let reply = try await perform(command, admission: admission)
        try access.validate(command, admission: admission)
        return reply
    }

    private func perform(_ command: RebrabScriptCommand, admission: DeputyAdmission?) async throws -> RebrabScriptReply {
        switch command {
        case let .section(action):
            try await section(action)
        case let .search(text):
            try search(text)
        case .settings:
            settings()
        case let .listItems(includingIcons):
            let items = launcher.items()
            return try .json(Inventory(items: items, applicationIcons: includingIcons ? icons(for: items) : nil))
        case .identifiers:
            return .identifiers(launcher.items().map(\.id))
        case let .showItem(id):
            try await show(id, Self.requireAdmission(admission))
        case let .press(id, click):
            let outcome = try await press(id, click, Self.requireAdmission(admission))
            return try Self.activation(outcome)
        case .listProfiles:
            return try .json(LauncherURIPayload.ProfileList(profiles: launcher.profiles(), activeProfileID: launcher.activeProfileID()))
        case let .applyProfile(id):
            return try await apply(id)
        }
        return .nothing
    }

    /// The launcher's versioned item list with one optional field. Fetch only already-screened bundle IDs.
    private nonisolated struct Inventory: Encodable {
        let version = LauncherURIPayload.version
        let items: [LauncherURIPayload.Item]
        let applicationIcons: [String: String]?
    }

    private func icons(for items: [LauncherURIPayload.Item]) -> [String: String] {
        var seen = Set<String>()
        var icons = [String: String]()
        var remaining = 750_000
        for item in items {
            guard seen.count < 128, remaining > 0 else { break }
            guard let bundle = item.bundleId, !bundle.isEmpty, seen.insert(bundle).inserted,
                  let png = icon(bundle), png.count <= remaining else { continue }
            icons[bundle] = png.base64EncodedString()
            remaining -= png.count
        }
        return icons
    }

    private static func requireAdmission(_ admission: DeputyAdmission?) throws -> DeputyAdmission {
        guard let admission, admission.isStillValid() else { throw RebrabScriptError.denied }
        return admission
    }

    private static func activation(_ outcome: MenuBarItemActivationOutcome) throws -> RebrabScriptReply {
        switch outcome {
        case let .completed(observed): .clicked(observed)
        case .permissionMissing: throw RebrabScriptError.missingAccessibility
        case .itemUnavailable: throw RebrabScriptError.unavailable
        case .zenModeOn: throw RebrabScriptError.zenActive
        case .activationFailed, .identityUnverified: throw RebrabScriptError.failed
        }
    }

    private func apply(_ id: UUID) async throws -> RebrabScriptReply {
        guard launcher.profiles().contains(where: { $0.id == id }) else { throw RebrabScriptError.unavailable }
        let result = try await launcher.applyProfile(id, .manual(.uri), nil)
        let payload = LauncherURIPayload.ProfileApplication(
            profileId: id.uuidString,
            outcome: LauncherProfileApplyOutcome(result: result),
            settingsApplied: result.settings.wereApplied,
            profileEpisode: nil,
            retryPending: result.retryPending
        )
        return try .json(payload)
    }
}
