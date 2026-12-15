//
//  AdapterLineSummary.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A shape-only summary of one adapter line, for Debug logs: its size, its keys and the
/// size of the artwork. It never includes a value, so no title or artist reaches a log.
public enum AdapterLineSummary {
    public static func describe(_ line: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return "\(line.count) bytes, not a JSON object"
        }
        var parts = ["\(line.count) bytes", "keys \(object.keys.sorted())"]
        if let payload = object["payload"] as? [String: Any] {
            parts.append("payload keys \(payload.keys.sorted())")
            if let artwork = payload["artworkData"] as? String {
                parts.append("artworkData \(artwork.count) characters")
            }
        }
        return parts.joined(separator: ", ")
    }
}
