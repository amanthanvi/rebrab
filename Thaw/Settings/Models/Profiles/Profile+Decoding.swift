//
//  Profile+Decoding.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

// MARK: - Default-backed decoding

nonisolated extension KeyedDecodingContainer {
    /// Decodes a value when the key is present and falls back to default
    /// when it is absent, which is how every profile snapshot field tolerates
    /// profiles written before the field existed.
    func decode<T: Decodable>(_ key: Key, default defaultValue: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? defaultValue
    }
}
