//
//  TriggerControls.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A single invitation to run an existing rule. Search never receives the rule or its readings.
public struct TriggerRunChoice: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let token: UUID

    public init(id: UUID, title: String, token: UUID) {
        self.id = id
        self.title = title
        self.token = token
    }
}

public enum TriggerControlState: Codable, Equatable, Sendable {
    case choices([TriggerRunChoice])
    case moreChoices(after: UUID, rows: [TriggerRunChoice])
    case watch(token: UUID, items: [String])
    case watchWidth(token: UUID?)

    /// Keep a frame below 16 KiB even when every character needs escaping.
    public static let maximumItems = 20
    public static let maximumChoices = ImportedTriggerDraftLimits.maximumTriggers
    private static let pageSize = 40

    /// Even a full import fits the socket's outbound budget. Each page continues only the
    /// exact catalog that preceded it. The first one replaces every earlier invitation.
    public static func catalog(_ choices: [TriggerRunChoice]) -> [Self] {
        var remaining = choices.prefix(maximumChoices)
        var result = [Self.choices(Array(remaining.prefix(pageSize)))]
        while remaining.count > pageSize {
            let token = remaining[remaining.startIndex + pageSize - 1].token
            remaining = remaining.dropFirst(pageSize)
            result.append(.moreChoices(after: token, rows: Array(remaining.prefix(pageSize))))
        }
        return result
    }

    var isValid: Bool {
        switch self {
        case let .choices(rows), let .moreChoices(_, rows):
            rows.count <= Self.pageSize && Set(rows.map(\.id)).count == rows.count
                && Set(rows.map(\.token)).count == rows.count && rows.allSatisfy {
                    !$0.title.isEmpty && $0.title.utf8.count <= 128 && $0.title.rangeOfCharacter(from: .controlCharacters) == nil
                }
        case .watchWidth: true
        case let .watch(_, items):
            items.count <= Self.maximumItems && Set(items).count == items.count && items.allSatisfy {
                !$0.isEmpty && $0.utf8.count <= 384 && $0.rangeOfCharacter(from: .controlCharacters) == nil
            }
        }
    }
}

public enum TriggerControlCommand: Codable, Equatable, Sendable {
    case run(id: UUID, token: UUID)
    /// Positions correspond to the current watch. No icon, title or bounds travel back.
    case samples(token: UUID, fingerprints: [Data?])
    case width(token: UUID, points: Double?)

    var isValid: Bool {
        switch self {
        case .run: true
        case let .width(_, points): points.map { $0.isFinite && $0 > 0 } ?? true
        case let .samples(_, samples):
            samples.count <= TriggerControlState.maximumItems && samples.allSatisfy { $0 == nil || $0?.count == 32 }
        }
    }
}
