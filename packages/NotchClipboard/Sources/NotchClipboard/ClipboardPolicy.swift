//
//  ClipboardPolicy.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation
import Synchronization

enum ClipboardFailure: Error, Equatable {
    case unavailable, invalid, revoked, stale, pinLimit, pinSize, failedClear, unsafePaste
}

/// A locked session or a replaced runtime retires every permit, including those
/// already waiting on the database or a pasteboard promise.
final class ClipboardGate: Sendable {
    private let generation = Mutex(UUID())
    private let open: @Sendable () -> Bool

    init(open: @escaping @Sendable () -> Bool) {
        self.open = open
    }

    func invalidate() {
        generation.withLock { $0 = UUID() }
    }

    func issue() -> Permit {
        Permit(gate: self, id: generation.withLock { $0 })
    }

    struct Permit: Sendable {
        fileprivate let gate: ClipboardGate
        fileprivate let id: UUID

        var current: Bool {
            gate.generation.withLock { $0 == id && gate.open() }
        }

        func check() throws {
            if !current { throw ClipboardFailure.revoked }
        }

        /// Serialize only the last durable step with revocation.
        func commit(_ operation: () throws -> Void) throws {
            try gate.generation.withLock { value in
                guard value == id, gate.open() else { throw ClipboardFailure.revoked }
                try operation()
            }
        }
    }
}

struct ClipboardSettings: Codable, Sendable, Equatable {
    static let currentDisclosure = 1
    var schema = 1
    var privacy = false
    var recording = false
    var disclosure = 0
    var retentionHours = 24
    var itemLimit = 100
    var deleteAfterDrag = false
    var richText = false
    var images = false
    var files = false
    var ignoredApps = [String]()

    var enabled: Bool {
        privacy && recording && disclosure == Self.currentDisclosure
    }

    var valid: Bool {
        schema == 1 && (1 ... 720).contains(retentionHours) && (1 ... 100).contains(itemLimit)
            && ignoredApps.count <= 100 && ignoredApps.allSatisfy(Self.validIdentifier)
    }

    static func validIdentifier(_ value: String) -> Bool {
        (1 ... 255).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0) || $0 == 45 || $0 == 46
        }
    }

    /// Only old schema-1 files may omit deleteAfterDrag. A present null or
    /// unknown key must never silently change the policy.
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 64 * 1024, var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClipboardFailure.invalid
        }
        let fields = ["schema", "privacy", "recording", "disclosure", "retentionHours", "itemLimit", "deleteAfterDrag", "richText", "images", "files", "ignoredApps"]
        if object["deleteAfterDrag"] == nil { object["deleteAfterDrag"] = false }
        guard Set(object.keys) == Set(fields) else { throw ClipboardFailure.invalid }
        let value = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: object))
        guard value.valid else { throw ClipboardFailure.invalid }
        return value
    }
}

enum Clip: Codable, Sendable, Equatable {
    case text(String)
    case rich(String, Data)
    case image(Data)
    case files([Data])

    static let textLimit = 512 * 1024
    static let richLimit = 1024 * 1024
    static let imageLimit = 8 * 1024 * 1024
    static let indexLimit = 64 * 1024

    enum Kind: String, Codable, Sendable {
        case text, rich, image, file
    }

    var kind: Kind {
        switch self {
        case .text: .text
        case .rich: .rich
        case .image: .image
        case .files: .file
        }
    }

    var valid: Bool {
        switch self {
        case let .text(value):
            !value.isEmpty && value.utf8.count <= Self.textLimit
        case let .rich(value, rtf):
            !value.isEmpty && value.utf8.count <= Self.textLimit && !rtf.isEmpty && rtf.count <= Self.richLimit
        case let .image(data):
            !data.isEmpty && data.count <= Self.imageLimit
        case let .files(bookmarks):
            (1 ... 32).contains(bookmarks.count) && bookmarks.allSatisfy { !$0.isEmpty && $0.count <= 128 * 1024 }
        }
    }

    var indexText: String {
        switch self {
        case let .text(text), let .rich(text, _): text
        case let .files(bookmarks): bookmarks.compactMap { Self.resolve($0)?.lastPathComponent }.joined(separator: ", ")
        case .image: ""
        }
    }

    static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
              url.isFileURL, !stale else { return nil }
        return url
    }
}

/// Never written outside authenticated ciphertext. The revision changes on
/// every replacement, including a change to the pin or the recognized text.
struct ClipRow: Codable, Sendable, Equatable, Identifiable {
    var id: UUID { revision }
    var revision = UUID()
    var captured: Date
    var expires: Date
    var app: String?
    var pinned = false
    var kind: Clip.Kind
    var preview: String
    var recognized: String?
    var fileCount: Int
    var digest: Data
    var bytes: Int

    init(clip: Clip, encoded: Data, app: String?, now: Date, settings: ClipboardSettings) {
        captured = now
        expires = now.addingTimeInterval(TimeInterval(settings.retentionHours * 3600))
        self.app = app
        kind = clip.kind
        preview = Self.bounded(clip.indexText)
        if case let .files(bookmarks) = clip { fileCount = bookmarks.count } else { fileCount = 0 }
        bytes = encoded.count
        digest = Data(SHA256.hash(data: encoded))
    }

    static func bounded(_ text: String) -> String {
        var bytes = text.utf8.prefix(Clip.indexLimit)
        while let last = bytes.last, last >= 128, String(bytes: bytes, encoding: .utf8) == nil { bytes = bytes.dropLast() }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            let token = term.lowercased()
            if token.hasPrefix("app:") {
                return app?.localizedCaseInsensitiveContains(String(token.dropFirst(4))) == true
            }
            if token.hasPrefix("kind:") {
                let value = token.dropFirst(5)
                return value == kind.rawValue || (kind == .rich && value == "text")
            }
            return preview.localizedCaseInsensitiveContains(token) || recognized?.localizedCaseInsensitiveContains(token) == true
        }
    }

    static func ranked(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.pinned != rhs.pinned { return lhs.pinned }
        if lhs.captured != rhs.captured { return lhs.captured > rhs.captured }
        return lhs.id.uuidString > rhs.id.uuidString
    }

    static func retained(_ rows: [Self], now: Date, settings: ClipboardSettings) throws -> [Self] {
        let ranked = rows.sorted(by: Self.ranked)
        var total = 0, pins = 0, count = 0
        return try ranked.filter { row in
            if row.pinned {
                pins += 1
                total += row.bytes
                guard pins <= 50 else { throw ClipboardFailure.pinLimit }
                guard total <= 128 * 1024 * 1024 else { throw ClipboardFailure.pinSize }
                return true
            }
            guard row.expires > now, count < settings.itemLimit, total + row.bytes <= 256 * 1024 * 1024 else { return false }
            count += 1
            total += row.bytes
            return true
        }
    }
}
