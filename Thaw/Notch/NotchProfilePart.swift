//
//  NotchProfilePart.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreFoundation
import Foundation

/// A profile's notch arrangement: which modules
/// are on and in what order, the tray's widgets, the appearance, and how the notch opens, plus
/// each module's presentation settings. Only the keys listed here and the keys each module
/// declares (`NotchModule.profileKeys`) are ever captured, applied or exported; "Use the notch",
/// permissions, network access, places, calendars and content never are.
nonisolated struct NotchProfilePart: Codable, Equatable, Sendable {
    /// The suite's settings, by their defaults key.
    var suite: [String: NotchProfileValue]
    /// Each module's presentation settings, by module ID, then by the key under its namespace.
    var modules: [String: [String: NotchProfileValue]]

    /// The suite keys a profile may carry. Not `NotchSuiteEnabled`: turning the suite on starts
    /// modules, which is the user's switch alone.
    static let suiteKeys: [String] = [
        "NotchEnabledModules", "NotchModuleOrder", "NotchDefaultPage",
        "NotchTrayLeadingWidget", "NotchTrayTrailingWidget",
        "NotchAppearance", "NotchHapticsOnHover",
        "NotchOpensOnHover", "NotchHoverDelay", "NotchOpensOnClick", "NotchAutoHideDelay",
        "NotchPreviewsOnHover", "NotchHotkeyHold", "NotchFilesHold", "NotchClipboardHold",
        "NotchEarWidth", "NotchDisplayChoice", "NotchShowsWithoutNotch",
    ]

    /// The key that lists the modules that are on; applied through the Settings switch.
    static let enabledModulesKey = "NotchEnabledModules"
    static let pageHolds = ["NotchFilesHold", "NotchClipboardHold"]
    static let followsTray = NotchProfileValue.string("followTray")

    /// The arrangement in `store` now: only the listed suite keys and each module's declared
    /// keys (`moduleKeys`), and only those that are set.
    static func capture(from store: UserDefaults, moduleKeys: [String: [String]]) -> NotchProfilePart {
        var suite: [String: NotchProfileValue] = [:]
        for key in suiteKeys {
            if let value = store.object(forKey: key).flatMap(NotchProfileValue.init(plist:)) {
                suite[key] = value
            }
        }
        // Preserve the difference between a new profile following the tray and an
        // older profile that did not have individual shortcuts.
        for key in pageHolds where suite[key] == nil { suite[key] = followsTray }
        var modules: [String: [String: NotchProfileValue]] = [:]
        for (module, keys) in moduleKeys {
            var values: [String: NotchProfileValue] = [:]
            for key in keys {
                if let value = store.object(forKey: Self.moduleDefaultsKey(module, key)).flatMap(NotchProfileValue.init(plist:)) {
                    values[key] = value
                }
            }
            if !values.isEmpty {
                modules[module] = values
            }
        }
        return NotchProfilePart(suite: suite, modules: modules)
    }

    /// Only what a profile may carry: anything else, as from a hand-edited or older file, goes.
    func restricted(toModuleKeys moduleKeys: [String: [String]]) -> NotchProfilePart {
        let allowedSuite = Set(Self.suiteKeys)
        var kept: [String: [String: NotchProfileValue]] = [:]
        for (module, values) in modules {
            let allowed = Set(moduleKeys[module] ?? [])
            let filtered = values.filter { allowed.contains($0.key) }
            if !filtered.isEmpty {
                kept[module] = filtered
            }
        }
        return NotchProfilePart(suite: suite.filter { allowedSuite.contains($0.key) }, modules: kept)
    }

    /// A module setting's key in the defaults, under the module's namespace (`NotchDefaults`).
    static func moduleDefaultsKey(_ module: String, _ key: String) -> String {
        "Notch.\(module).\(key)"
    }
}

extension NotchModuleRegistry {
    /// An export retains an imported module's declared presentation keys even when this
    /// build can't run the module. Capturing and applying still use only offered modules.
    @MainActor static var profileModuleKeys: [String: [String]] {
        Dictionary(all.map { ($0.id.rawValue, $0.type.profileKeys) }, uniquingKeysWith: { first, _ in first })
    }
}

extension Profile {
    /// The profile with its notch part cut to what a profile may carry, so an export never
    /// takes a key the notes leave out, even from a file edited by hand and imported.
    @MainActor
    func withExportableNotch() -> Profile {
        var profile = self
        profile.notch = notch?.restricted(toModuleKeys: NotchModuleRegistry.profileModuleKeys)
        return profile
    }
}

/// One stored value of a notch arrangement, in the kinds the notch's settings use.
nonisolated enum NotchProfileValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case strings([String])
    case table([String: NotchProfileValue])

    /// The value of a defaults object, or nil for a kind the notch never stores.
    init?(plist: Any) {
        switch plist {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            self = .bool(number.boolValue)
        case let number as NSNumber:
            guard number.doubleValue.isFinite else { return nil }
            self = .number(number.doubleValue)
        case let string as String:
            self = .string(string)
        case let strings as [String]:
            self = .strings(strings)
        case let table as [String: Any]:
            var values: [String: NotchProfileValue] = [:]
            for (key, value) in table {
                guard let converted = NotchProfileValue(plist: value) else { return nil }
                values[key] = converted
            }
            self = .table(values)
        default:
            return nil
        }
    }

    /// The value as the defaults store it.
    var plist: Any {
        switch self {
        case let .bool(value): value
        case let .number(value): value
        case let .string(value): value
        case let .strings(value): value
        case let .table(value): value.mapValues(\.plist)
        }
    }

    var strings: [String]? {
        if case let .strings(value) = self { return value }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String].self) {
            self = .strings(value)
        } else {
            self = try .table(container.decode([String: NotchProfileValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .strings(value): try container.encode(value)
        case let .table(value): try container.encode(value)
        }
    }
}
