//
//  BluetoothAddressHasher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

/// Turns a Bluetooth address into the keyed hash a trigger keeps. The key is random, kept per install outside the
/// trigger file, and never leaves this Mac, so the hashes tell another process nothing without it.
public struct BluetoothAddressHasher: Sendable {
    /// The install's key, or nil when it can't be read, in which case nothing is hashed and readings stay unknown.
    private let key: @Sendable () -> Data?

    public init(key: @escaping @Sendable () -> Data?) {
        self.key = key
    }

    private func symmetricKey() -> SymmetricKey? {
        guard let key = key(), key.count >= 16 else { return nil }
        return SymmetricKey(data: key)
    }

    /// The hex HMAC-SHA256 of the address in its normalized form, or nil for an address that isn't six bytes or when
    /// there is no key.
    public func hash(_ address: String) -> String? {
        guard let normalized = BluetoothCondition.normalized(address: address), let key = symmetricKey() else { return nil }
        return Self.hex(HMAC<SHA256>.authenticationCode(for: Data(normalized.utf8), using: key))
    }

    /// Names the key without revealing it: the first eight bytes of its HMAC over a fixed label. A trigger keeps it
    /// beside its hash, so a hash made by a key that has since been replaced is known for what it is. Nil without a key.
    public var keyID: String? {
        guard let key = symmetricKey() else { return nil }
        return Self.hex(HMAC<SHA256>.authenticationCode(for: Data("key-id".utf8), using: key)).prefix(16).description
    }

    private static func hex(_ code: some Sequence<UInt8>) -> String {
        code.map { String(format: "%02x", $0) }.joined()
    }
}
