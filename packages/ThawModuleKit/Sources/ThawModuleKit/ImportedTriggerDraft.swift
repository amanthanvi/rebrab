//
//  ImportedTriggerDraft.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The host and the module share this small subset of a trigger. Conditions are flat and cannot carry scripts.
/// The host resolves every profile switch against the IDs assigned by the profile import before writing the key.
public struct ImportedTriggerDraft: Codable, Equatable, Sendable {
    public enum Combination: String, Codable, Sendable {
        case all
        case any
    }

    public enum Comparison: String, Codable, Sendable {
        case below
        case above
    }

    public enum Condition: Codable, Equatable, Sendable {
        case appRunning(bundleID: String, name: String)
        case appFrontmost(bundleID: String, name: String)
        case batteryLevel(comparison: Comparison, percent: Int)
        case onBatteryPower
        case onExternalPower
        case charging
        case wifiDisconnected

        var isValid: Bool {
            switch self {
            case let .appRunning(bundleID, name), let .appFrontmost(bundleID, name):
                ImportedTriggerDraftLimits.isBundleID(bundleID) && ImportedTriggerDraftLimits.isName(name)
            case let .batteryLevel(_, percent): (1 ... 99).contains(percent)
            case .onBatteryPower, .onExternalPower, .charging, .wifiDisconnected: true
            }
        }
    }

    public struct Target: Codable, Equatable, Sendable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public enum Action: Codable, Equatable, Sendable {
        case showItems(targets: [Target])
        case switchProfile(profileID: UUID, name: String, restorePrevious: Bool)
    }

    public var id: UUID
    public var combination: Combination
    public var conditions: [Condition]
    public var action: Action
    public var isEnabled = false

    public init(id: UUID = UUID(), combination: Combination = .all, conditions: [Condition], action: Action) {
        self.id = id
        self.combination = combination
        self.conditions = conditions
        self.action = action
    }

    public init(id: UUID = UUID(), appBundleID: String, appName: String, targets: [Target]) {
        self.init(id: id, conditions: [.appRunning(bundleID: appBundleID, name: appName)], action: .showItems(targets: targets))
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        combination = try fields.decode(Combination.self, forKey: .combination)
        let tests = try fields.decode([SingleCase<Condition>].self, forKey: .conditions)
        conditions = tests.map(\.value)
        action = try fields.decode(SingleCase<Action>.self, forKey: .action).value
        isEnabled = try fields.decode(Bool.self, forKey: .isEnabled)
    }

    private struct CaseKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    /// Reject unknown siblings and fields before synthesized enum decoding drops
    /// them. In particular, a condition with a network filter must not become a
    /// general Wi-Fi disconnection rule.
    private struct SingleCase<Value: Decodable>: Decodable {
        let value: Value
        init(from decoder: any Decoder) throws {
            let tags = try decoder.container(keyedBy: CaseKey.self)
            guard tags.allKeys.count == 1, let tag = tags.allKeys.first else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected one trigger choice"))
            }
            let expected: Set<String>
            switch tag.stringValue {
            case "appRunning", "appFrontmost": expected = ["bundleID", "name"]
            case "batteryLevel": expected = ["comparison", "percent"]
            case "onBatteryPower", "onExternalPower", "charging", "wifiDisconnected": expected = []
            case "showItems": expected = ["targets"]
            case "switchProfile": expected = ["profileID", "name", "restorePrevious"]
            default: throw DecodingError.dataCorruptedError(forKey: tag, in: tags, debugDescription: "Unknown trigger choice")
            }
            let fields = try tags.nestedContainer(keyedBy: CaseKey.self, forKey: tag)
            guard Set(fields.allKeys.map(\.stringValue)) == expected else {
                throw DecodingError.dataCorruptedError(forKey: tag, in: tags, debugDescription: "Unexpected trigger fields")
            }
            value = try Value(from: decoder)
        }
    }

    public var isWithinLimits: Bool {
        guard (1 ... ImportedTriggerDraftLimits.maximumConditions).contains(conditions.count),
              conditions.allSatisfy(\.isValid)
        else { return false }
        switch action {
        case let .showItems(targets):
            return targets.count <= ImportedTriggerDraftLimits.maximumItems
                && ImportedTriggerDraftLimits.areValidItems(targets.map { ($0.id, $0.name) })
        case let .switchProfile(_, name, _):
            return ImportedTriggerDraftLimits.isName(name)
        }
    }

    public enum Test: Hashable, Sendable {
        case app(String)
        case frontmost(String)
        case battery(Comparison, Int)
        case onBatteryPower
        case onExternalPower
        case charging
        case wifiDisconnected
    }

    public enum Effect: Hashable, Sendable {
        case items(Set<String>)
        case profile(UUID, Bool)
    }

    /// Names and row order can change between imports. Keep comparisons and restoration choices distinct.
    public struct Signature: Hashable, Sendable {
        let combination: Combination
        let tests: Set<Test>
        let effect: Effect

        public init(combination: Combination, tests: Set<Test>, effect: Effect) {
            self.combination = tests.count > 1 ? combination : .all
            self.tests = tests
            self.effect = effect
        }
    }

    public var signature: Signature {
        let tests = conditions.map { condition -> Test in
            switch condition {
            case let .appRunning(bundleID, _): .app(bundleID)
            case let .appFrontmost(bundleID, _): .frontmost(bundleID)
            case let .batteryLevel(comparison, percent): .battery(comparison, percent)
            case .onBatteryPower: .onBatteryPower
            case .onExternalPower: .onExternalPower
            case .charging: .charging
            case .wifiDisconnected: .wifiDisconnected
            }
        }
        let effect: Effect = switch action {
        case let .showItems(targets): .items(Set(targets.map(\.id)))
        case let .switchProfile(id, _, restore): .profile(id, restore)
        }
        return Signature(combination: combination, tests: Set(tests), effect: effect)
    }
}

/// Version 1 held only app-running rules showing items. Read those in place, including a queue left by a previous build.
/// Decode at most the first 50 records individually so a malformed one cannot suppress the other drafts.
public struct ImportedTriggerDraftBatch: Codable, Sendable {
    public let version: Int
    public let rules: [ImportedTriggerDraft]

    public init(rules: [ImportedTriggerDraft]) {
        version = 2
        self.rules = rules
    }

    public static func read(_ data: Data?) -> [ImportedTriggerDraft] {
        guard let data, data.count <= ImportedTriggerDraftLimits.maximumBytes else { return [] }
        return (try? JSONDecoder().decode(Self.self, from: data))?.rules ?? []
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == 1 || version == 2 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "Unsupported trigger draft version")
        }
        var array = try container.nestedUnkeyedContainer(forKey: .rules)
        var drafts = [ImportedTriggerDraft]()
        while !array.isAtEnd, array.currentIndex < ImportedTriggerDraftLimits.maximumDrafts {
            let record = try array.superDecoder()
            let draft = version == 1 ? try? Legacy(from: record).draft : try? ImportedTriggerDraft(from: record)
            if var draft, draft.isWithinLimits {
                draft.isEnabled = false
                drafts.append(draft)
            }
        }
        self.init(rules: drafts)
    }

    private struct Legacy: Decodable {
        var id: UUID
        var appBundleID: String
        var appName: String
        var targets: [ImportedTriggerDraft.Target]

        var draft: ImportedTriggerDraft {
            ImportedTriggerDraft(id: id, appBundleID: appBundleID, appName: appName, targets: targets)
        }
    }
}
