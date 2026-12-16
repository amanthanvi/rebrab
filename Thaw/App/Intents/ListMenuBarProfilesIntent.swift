//
//  ListMenuBarProfilesIntent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents

/// Lists the saved menu bar profiles, in the manifest's order, as entities Apply Menu Bar Profile takes (SET-021). The
/// names come from the person's manifest. Require an unlocked device for the result, without asking for
/// Accessibility or Menu Bar Access. `isActive` needs Rebrab running and is false otherwise.
struct ListMenuBarProfilesIntent: AppIntent {
    static nonisolated(unsafe) var title: LocalizedStringResource = "List Menu Bar Profiles"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "List your saved Rebrab menu bar profiles, and which one is active.",
        categoryName: "Profiles"
    )

    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    /// The query perform reads; a test's own manifest stands in for the person's.
    @TaskLocal static var queryForTesting: ProfileEntityQuery?

    func perform() async throws -> some IntentResult & ReturnsValue<[ProfileEntity]> {
        await .result(value: (Self.queryForTesting ?? ProfileEntityQuery()).allProfiles())
    }
}
