//
//  FocusFilterIntent.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppIntents

/// An entity representing a Thaw profile, exposed to the system
/// so users can pick one when configuring a Focus Filter.
struct ProfileEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Menu Bar Profile"
    }

    /// AppEntity requires a nonisolated mutable static var here. The query
    /// has no stored state, so there is nothing to race on.
    static nonisolated(unsafe) var defaultQuery = ProfileEntityQuery()

    var id: String
    @Property(title: "Name")
    var name: String
    /// Whether it is Rebrab's active profile now; false while Rebrab isn't running (SET-021).
    @Property(title: "Active")
    var isActive: Bool

    init(id: String, name: String, isActive: Bool = false) {
        self.id = id
        self.name = name
        self.isActive = isActive
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name))
    }
}

/// Queries the on-disk profile manifest so the system can list
/// available profiles without the app; only `isActive` reads the running app.
struct ProfileEntityQuery: EntityQuery {
    /// The profile manifest to read; tests point it at a temporary file.
    var manifestURL: URL? = FileManager.default.urls(
        for: .applicationSupportDirectory,
        in: .userDomainMask
    ).first?.appendingPathComponent("Rebrab/Profiles/profiles.json")

    func entities(for identifiers: [String]) async throws -> [ProfileEntity] {
        await allProfiles().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ProfileEntity] {
        await allProfiles()
    }

    /// Every profile in the manifest's order. `isActive` is decided here only, so a resolved entity and List Menu Bar
    /// Profiles agree, by `list-profiles`' rule (`LauncherURIPayload.ProfileList`): an active ID with no manifest entry
    /// marks nothing active.
    func allProfiles() async -> [ProfileEntity] {
        guard let manifestURL, let data = try? Data(contentsOf: manifestURL) else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifests = try? decoder.decode(
            [ProfileMetadata].self, from: data
        ) else { return [] }

        let list = await LauncherURIPayload.ProfileList(profiles: manifests, activeProfileID: Self.activeProfileID())
        return list.profiles.map {
            ProfileEntity(id: $0.id, name: $0.name, isActive: $0.isActive)
        }
    }

    /// The running app's active profile, nil without app state.
    @MainActor
    private static func activeProfileID() -> UUID? {
        thawAppState()?.profileManager.activeProfileID
    }
}

/// Focus Filter that applies a Thaw profile when a Focus mode activates.
/// Appears in System Settings → Focus → [mode] → Focus Filters → Add "Thaw".
struct ThawFocusFilter: SetFocusFilterIntent {
    // AppIntent requires nonisolated mutable static vars for title and
    // description. Both are never reassigned, so there is nothing to race on.
    static nonisolated(unsafe) var title: LocalizedStringResource = "Set Menu Bar Profile"
    #if DEBUG
        static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
            "Apply a Rebrab menu bar profile, quiet the notch, or both, while this Focus is on.",
            categoryName: "Profiles"
        )
    #else
        static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
            "Apply a Rebrab menu bar profile while this Focus is on.",
            categoryName: "Profiles"
        )
    #endif

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "Set Menu Bar Profile",
            subtitle: LocalizedStringResource(stringLiteral: [
                profile.map { "Profile: \($0.name)" } ?? "No profile selected",
                quietsNotch ? "Notch quieted" : nil,
            ].compactMap(\.self).joined(separator: ", "))
        )
    }

    @Parameter(title: "Profile")
    var profile: ProfileEntity?

    // App Intents extracts parameters at build time, before the module registry can filter them.
    #if DEBUG
        /// The suite reads the switch from the system's Focus filter state (`NotchFocusQuiet`).
        @Parameter(title: "Quiet the notch", description: "Only urgent notch activities show while this Focus is on.", default: false)
        var quietsNotch: Bool
    #else
        var quietsNotch: Bool { false }
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let profile,
              UUID(uuidString: profile.id) != nil
        else {
            // No profile: Focus deactivated, or a filter that only quiets the notch. Clear the
            // stored profile and notify; listeners read the system's Focus filter state.
            UserDefaults.standard.removeObject(forKey: "FocusFilterRequestedProfileID")
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.amanthanvi.rebrab.focusFilterDeactivated"),
                object: nil,
                deliverImmediately: true
            )
            return .result()
        }

        UserDefaults.standard.set(
            profile.id,
            forKey: "FocusFilterRequestedProfileID"
        )
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.amanthanvi.rebrab.focusFilterActivated"),
            object: nil,
            userInfo: ["profileID": profile.id],
            deliverImmediately: true
        )

        return .result()
    }
}
