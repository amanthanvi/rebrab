//
//  ControlGreeting.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The server supplies a fresh 16-byte nonce in lowercase hex for each connection.
/// The transport owns randomness, peer verification and single use.
public struct ControlGreeting: Equatable, Sendable {
    public enum Scheme: String, Sendable {
        case rebrab = "rebrab"
        case test = "rebrab-test"
    }

    /// Includes the final LF and allows for the longer test scheme.
    public static let maximumBytes = 57
    public let scheme: Scheme
    public let nonce: String

    public init?(scheme: Scheme, nonce: String) {
        let digits = "0123456789abcdef".utf8
        guard nonce.utf8.count == 32, nonce.utf8.allSatisfy(digits.contains) else { return nil }
        self.scheme = scheme
        self.nonce = nonce
    }

    public init?(decoding data: Data) {
        guard let fields = ControlLine.fields(in: data, limit: Self.maximumBytes),
              fields.count == 2, let scheme = Scheme(rawValue: fields[0])
        else { return nil }
        self.init(scheme: scheme, nonce: fields[1])
    }

    public var encoded: Data {
        Data("\(ControlLine.prefix)\(scheme.rawValue) \(nonce)\n".utf8)
    }
}

enum ControlLine {
    static let prefix = "REBRABCTL 1 "

    /// Accept exactly one complete line. Reject control bytes and non-ASCII before
    /// decoding so Unicode equivalence cannot turn an invalid token into a valid one.
    static func fields(in data: Data, limit: Int) -> [String]? {
        let printable = UInt8(ascii: " ")...UInt8(ascii: "~")
        guard data.count <= limit, data.last == UInt8(ascii: "\n"),
              data.dropLast().allSatisfy(printable.contains),
              let line = String(bytes: data.dropLast(), encoding: .ascii), line.hasPrefix(prefix)
        else { return nil }
        return line.dropFirst(prefix.count)
            .split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
            .map(String.init)
    }
}
