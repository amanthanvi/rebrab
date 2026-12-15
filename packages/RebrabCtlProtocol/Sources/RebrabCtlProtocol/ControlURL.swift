//
//  ControlURL.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Classify raw event bytes before any URL parser can normalize them. Only ordinary
/// events may fall through. The host must authenticate and consume a recognizable
/// nonce even if the command is invalid.
public enum ControlURL: Equatable, Sendable {
    case ordinary
    case invalid(nonce: String?)
    case request(ControlGreeting, ControlRequest)

    public static let maximumBytes = 8192

    public init(decoding data: Data, scheme: ControlGreeting.Scheme) {
        let bounded = data.prefix(Self.maximumBytes)
        let head = bounded.prefix { !"?#".utf8.contains($0) }
        let start = head.prefix { !"/\\".utf8.contains($0) }
        let body = start.firstIndex(of: UInt8(ascii: ":")).map { head.suffix(from: $0 + 1) } ?? head
        let path = body.drop { $0 <= UInt8(ascii: " ") || "/\\".utf8.contains($0) }
        let authority = path.prefix { !"/\\".utf8.contains($0) }
        // An incomplete authority might hide a reserved host behind long credentials.
        guard authority.endIndex != bounded.endIndex || bounded.count == data.count else {
            self = .invalid(nonce: nil)
            return
        }
        guard Self.isReserved(authority) else {
            self = .ordinary
            return
        }
        let token = path.dropFirst(authority.count + 1).prefix { !"/\\".utf8.contains($0) }
        let nonce = String(bytes: token, encoding: .ascii)?.removingPercentEncoding?.lowercased()
        let greeting = nonce.flatMap { ControlGreeting(scheme: scheme, nonce: $0) }
        guard let greeting, data.count <= Self.maximumBytes,
              let raw = String(data: data, encoding: .ascii), raw.hasPrefix(greeting.urlPrefix),
              let request = ControlRequest(decoding: raw.dropFirst(greeting.urlPrefix.count)),
              request.encoded(for: greeting) == data
        else {
            self = .invalid(nonce: greeting?.nonce)
            return
        }
        self = .request(greeting, request)
    }

    /// Be conservative about escaped hosts, credentials and malformed separators.
    /// This recognition never supplies the spelling used for acceptance.
    private static func isReserved(_ authority: Data) -> Bool {
        guard let text = String(bytes: authority, encoding: .utf8),
              let decoded = text.removingPercentEncoding else { return true }
        if hasControlPrefix(decoded) { return true }
        guard decoded.utf8.contains(UInt8(ascii: "%")) else { return false }
        // Recognize nested escapes without reparsing the whole authority once per layer.
        // A literal percent in user information is not itself a control prefix.
        var bytes: [UInt8] = []
        for byte in decoded.utf8 {
            bytes.append(byte)
            while bytes.count >= 3, bytes[bytes.count - 3] == UInt8(ascii: "%"),
                  let high = hex(bytes[bytes.count - 2]), let low = hex(bytes[bytes.count - 1]) {
                bytes.removeLast(3)
                bytes.append(high * 16 + low)
            }
        }
        return hasControlPrefix(String(decoding: bytes, as: UTF8.self))
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48 ... 57: byte - 48
        case 65 ... 70: byte - 55
        case 97 ... 102: byte - 87
        default: nil
        }
    }

    private static func hasControlPrefix(_ decoded: String) -> Bool {
        let ignored = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
        let visible = decoded.precomposedStringWithCompatibilityMapping.components(separatedBy: ignored).joined()
        let components = visible.lowercased().utf8.split { "@:/\\[]".utf8.contains($0) }
        return components.contains { $0.starts(with: "ctl-".utf8) }
    }
}

private extension ControlGreeting {
    var urlPrefix: String { "\(scheme.rawValue)://ctl-v1/\(nonce)/" }
}

extension ControlRequest {
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Encode using only the verified greeting. No URL normalization or form encoding.
    public func encoded(for greeting: ControlGreeting) -> Data? {
        var pairs = [String]()
        for field in command.shape.fieldOrder {
            guard let value = fields[field] else { continue }
            guard let escaped = value.addingPercentEncoding(withAllowedCharacters: Self.unreserved) else { return nil }
            pairs.append("\(field.rawValue)=\(escaped)")
        }
        let query = pairs.isEmpty ? "" : "?" + pairs.joined(separator: "&")
        let data = Data((greeting.urlPrefix + command.rawValue + query).utf8)
        return data.count <= ControlURL.maximumBytes ? data : nil
    }

    fileprivate init?(decoding tail: Substring) {
        let parts = tail.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let command = ControlCommand(rawValue: String(parts[0])) else { return nil }
        var fields = [ControlField: String]()
        if parts.count == 2 {
            let limit = command.shape.fieldOrder.count
            let pairs = parts[1].split(separator: "&", maxSplits: limit, omittingEmptySubsequences: false)
            guard pairs.count <= limit else { return nil }
            for pair in pairs {
                let entry = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard entry.count == 2, let field = ControlField(rawValue: String(entry[0])),
                      fields[field] == nil, let value = String(entry[1]).removingPercentEncoding
                else { return nil }
                fields[field] = value
            }
        }
        try? self.init(command: command, fields: fields)
    }
}
