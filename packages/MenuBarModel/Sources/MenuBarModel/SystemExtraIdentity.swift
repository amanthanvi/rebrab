//
//  SystemExtraIdentity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// Only exact names published by SystemUIServer can identify one of its extras.
/// The first two identifiers come from the macOS 27 menu bundles. AX labels can
/// name the extra on a child button instead of its otherwise anonymous parent.
private enum SystemExtraName: String {
    case timeMachine = "com.apple.menuextra.TimeMachine"
    case vpn = "com.apple.menuextra.vpn"
    case siri = "Siri"

    init?(label: String) {
        switch label {
        case "Time Machine", "TimeMachine", "com.apple.menuextra.TimeMachine",
             "TimeMachineMenuExtra.TMMenuExtraHost", "TimeMachine.TMMenuExtraHost", "SystemStatusItem.TimeMachine":
            self = .timeMachine
        case "VPN", "com.apple.menuextra.vpn", "SystemStatusItem.VPN":
            self = .vpn
        case "Siri", "com.apple.menuextra.siri", "SystemStatusItem.Siri":
            self = .siri
        default:
            return nil
        }
    }
}

enum SystemExtraIdentity {
    static func resolve(identifier: String?, description: String?, title: String?) -> String? {
        let matches = Set([identifier, description, title].compactMap { $0.flatMap(SystemExtraName.init(label:)) })
        guard !matches.isEmpty else { return nil }
        // A conflicting title must not fall through to the ordinary identifier
        // fallback. This non-addressable tag never identifies an Apple switch.
        guard matches.count == 1 else { return "UnidentifiedSystemExtra" }
        if let identifier, !identifier.isEmpty, SystemExtraName(label: identifier) == nil { return nil }
        return matches.first?.rawValue
    }
}
