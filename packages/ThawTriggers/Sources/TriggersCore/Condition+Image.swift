//
//  Condition+Image.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A reference is a digest of a trusted crop. Never keep a copy of the picture in a rule.
public struct ItemImageCondition: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case changed
        case matches
        case differs
    }

    public var item: ItemTarget?
    public var mode: Mode
    public var reference: Data?

    public init(item: ItemTarget? = nil, mode: Mode = .changed, reference: Data? = nil) {
        self.item = item
        self.mode = mode
        self.reference = reference
    }

    var isValid: Bool {
        guard let item, !item.name.isEmpty, !item.id.isEmpty, item.id.utf8.count <= 384,
              item.id.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        return mode == .changed ? reference == nil : reference?.count == 32
    }

    var summary: String {
        guard let item else { return String(localized: "Choose an icon to watch") }
        switch mode {
        case .changed: return String(localized: "\(item.name) changed in the last 10 seconds")
        case .matches: return String(localized: "\(item.name) matches the saved icon")
        case .differs: return String(localized: "\(item.name) differs from the saved icon")
        }
    }

    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        guard isValid, let item, let sample = environment.itemImages[item.id],
              sample.isFresh(at: environment.imageTime) else { return .unknown }
        switch mode {
        case .changed: return Truth(sample.changedUntil.map { $0 > environment.imageTime } ?? false)
        case .matches: return Truth(sample.digest == reference)
        case .differs: return Truth(sample.digest != reference)
        }
    }
}

struct ItemImageReading: Equatable, Sendable {
    let digest: Data
    let sampled: Date
    let changedUntil: Date?

    var expires: Date { sampled.addingTimeInterval(15) }

    func isFresh(at date: Date) -> Bool {
        sampled <= date && date < expires
    }
}

extension TriggerEnvironment {
    var imageTime: Date { imageDate ?? now }

    var nextImageChange: Date? {
        itemImages.values.compactMap { sample in
            if let end = sample.changedUntil, end > imageTime { return min(end, sample.expires) }
            return sample.expires
        }.min()
    }

    mutating func readImage(_ digest: Data?, for id: String) {
        guard let digest, digest.count == 32 else {
            itemImages[id] = nil
            return
        }
        var changedUntil: Date?
        if let previous = itemImages[id], previous.isFresh(at: imageTime) {
            changedUntil = previous.digest == digest ? previous.changedUntil : imageTime.addingTimeInterval(10)
        }
        itemImages[id] = ItemImageReading(digest: digest, sampled: imageTime, changedUntil: changedUntil)
    }

    public func imageReference(for id: String, at date: Date = .now) -> Data? {
        guard let image = itemImages[id], image.isFresh(at: date) else { return nil }
        return image.digest
    }
}

extension Condition {
    var watchedImages: [String] {
        switch self {
        case let .itemImage(condition): condition.item.map { [$0.id] } ?? []
        case let .all(parts), let .any(parts): parts.flatMap(\.watchedImages)
        default: []
        }
    }
}

extension TriggerEngine {
    /// A delayed start can settle before the expiry callback at the very same deadline.
    /// Advance just the icon readings, preserving the source's separate calendar clock.
    var currentReading: TriggerEnvironment {
        var reading = environment
        reading.imageDate = imageEpoch.map { epoch in
            let ticks = max(epoch.ticks, clock.continuousNanoseconds()) - epoch.ticks
            return epoch.date.addingTimeInterval(Double(ticks) / 1e9)
        }
        return reading
    }
}
