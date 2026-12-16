//
//  AutomaticProfileChoice.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

/// Which profile switches in when no Focus profile is in charge, at launch and when a Focus ends:
/// the current Space's profile wins over the display's.
/// Codable so a Focus session can keep the choice from its start (FocusProfileSession).
nonisolated enum AutomaticProfileChoice: Codable, Equatable {
    case space(key: String)
    case display(uuid: String)
    case displaySet(identifiers: Set<String>)
    case none

    static func choose(spaceKey: String?, spaceHasProfile: (String) -> Bool, displayUUID: String?) -> Self {
        if let spaceKey, spaceHasProfile(spaceKey) {
            return .space(key: spaceKey)
        }
        if let displayUUID {
            return .display(uuid: displayUUID)
        }
        return .none
    }
}
