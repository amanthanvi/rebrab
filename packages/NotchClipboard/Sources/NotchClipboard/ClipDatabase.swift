//
//  ClipDatabase.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation
import LocalAuthentication
import Security
import SQLite3

enum ClipboardKey: String, Sendable {
    case history, settings
}

protocol ClipboardKeyProviding: Sendable {
    func key(_ account: ClipboardKey, create: Bool) throws -> SymmetricKey
    func delete(_ account: ClipboardKey) throws
}

/// The app ships without a profile for the data protection keychain.
/// Login Keychain items stay local. The session gate separately checks
/// that the console is unlocked.
struct ClipboardKeychain: ClipboardKeyProviding {
    let service: String

    func query(_ account: ClipboardKey) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: context,
        ]
    }

    func key(_ account: ClipboardKey, create: Bool) throws -> SymmetricKey {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound, create else { throw ClipboardFailure.unavailable }
        let key = SymmetricKey(size: .bits256)
        var item = query(account)
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ClipboardFailure.unavailable }
        return key
    }

    func delete(_ account: ClipboardKey) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ClipboardFailure.failedClear }
    }
}

/// No paths, queries, dates, digests or counts belong in SQLite's plaintext
/// schema. A random opaque revision binds each box to its row and role.
struct ClipboardCipher {
    let key: SymmetricKey

    func seal(_ data: Data, label: String) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, authenticating: Data(label.utf8))
        guard let combined = box.combined else { throw ClipboardFailure.invalid }
        return combined
    }

    func open(_ data: Data, label: String) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(label.utf8))
        } catch {
            throw ClipboardFailure.invalid
        }
    }
}

/// A short-lived connection confined to one serial store transaction.
final class ClipDatabase {
    private let handle: OpaquePointer
    private let cipher: ClipboardCipher

    init(url: URL, key: SymmetricKey) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        // Foundation may normalize /private/var to /var. Resolve only the
        // parent with realpath, so NOFOLLOW still rejects a substituted file.
        guard let directory = realpath(url.deletingLastPathComponent().path, nil) else { throw ClipboardFailure.unavailable }
        defer { free(directory) }
        let path = String(cString: directory) + "/" + url.lastPathComponent
        guard sqlite3_open_v2(path, &database, flags, nil) == SQLITE_OK, let database else {
            sqlite3_close(database)
            throw ClipboardFailure.unavailable
        }
        handle = database
        cipher = ClipboardCipher(key: key)
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 10 * 1024 * 1024)
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF")
        try execute("CREATE TABLE IF NOT EXISTS clips (id TEXT PRIMARY KEY, header BLOB NOT NULL, body BLOB NOT NULL, created INTEGER DEFAULT 0) WITHOUT ROWID")
    }

    deinit {
        sqlite3_close(handle)
    }

    func run<T>(permit: ClipboardGate.Permit, _ body: (ClipDatabase) throws -> T) throws -> T {
        try permit.check()
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body(self)
            try permit.commit { try execute("COMMIT") }
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func load() throws -> [ClipRow] {
        let statement = try prepare("SELECT id, header FROM clips LIMIT 152")
        defer { sqlite3_finalize(statement) }
        var rows = [ClipRow]()
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW, rows.count < 151,
                  sqlite3_column_bytes(statement, 0) == 36,
                  let id = sqlite3_column_text(statement, 0) else { throw ClipboardFailure.invalid }
            rows.append(try decodeHeader(statement, column: 1, revision: String(cString: id)))
        }
    }

    func find(_ id: UUID) throws -> ClipRow? {
        let statement = try prepare("SELECT header FROM clips WHERE id = ?", revision: id)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw ClipboardFailure.unavailable }
        return try decodeHeader(statement, column: 0, revision: id.uuidString)
    }

    private func decodeHeader(_ statement: OpaquePointer, column: Int32, revision: String) throws -> ClipRow {
        let header = try read(statement, column: column, limit: 160 * 1024)
        let index = try cipher.open(header, label: "header." + revision)
        let row = try PropertyListDecoder().decode(ClipRow.self, from: index)
        guard row.revision.uuidString == revision else { throw ClipboardFailure.invalid }
        return row
    }

    func payload(_ row: ClipRow) throws -> Data {
        let statement = try prepare("SELECT body FROM clips WHERE id = ?", revision: row.revision)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw ClipboardFailure.stale }
        let box = try read(statement, column: 0, limit: 9 * 1024 * 1024)
        let data = try cipher.open(box, label: "body." + row.id.uuidString)
        guard data.count == row.bytes, Data(SHA256.hash(data: data)) == row.digest else { throw ClipboardFailure.invalid }
        return data
    }

    func insert(_ row: ClipRow, encoded: Data) throws {
        let statement = try prepare("INSERT INTO clips(id,header,body) VALUES (?,?,?)", revision: row.id)
        defer { sqlite3_finalize(statement) }
        let header = try cipher.seal(PropertyListEncoder().encode(row), label: "header." + row.id.uuidString)
        let payload = try cipher.seal(encoded, label: "body." + row.id.uuidString)
        try bind(header, statement: statement, column: 2)
        try bind(payload, statement: statement, column: 3)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw ClipboardFailure.unavailable }
    }

    func updateExpiry(_ row: ClipRow) throws {
        let statement = try prepare("UPDATE clips SET header = ?2 WHERE id = ?1", revision: row.id)
        defer { sqlite3_finalize(statement) }
        let header = try cipher.seal(PropertyListEncoder().encode(row), label: "header." + row.id.uuidString)
        try bind(header, statement: statement, column: 2)
        guard sqlite3_step(statement) == SQLITE_DONE, sqlite3_changes(handle) == 1 else { throw ClipboardFailure.stale }
    }

    func remove(_ id: UUID) throws {
        let statement = try prepare("DELETE FROM clips WHERE id = ?", revision: id)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE, sqlite3_changes(handle) == 1 else { throw ClipboardFailure.stale }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw ClipboardFailure.unavailable }
    }

    private func prepare(_ sql: String, revision: UUID? = nil) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ClipboardFailure.unavailable
        }
        if let revision, sqlite3_bind_text(statement, 1, revision.uuidString, -1, Self.transient) != SQLITE_OK {
            sqlite3_finalize(statement)
            throw ClipboardFailure.unavailable
        }
        return statement
    }

    private func bind(_ data: Data, statement: OpaquePointer, column: Int32) throws {
        let status = data.withUnsafeBytes { buffer in
            sqlite3_bind_blob(statement, column, buffer.baseAddress, Int32(buffer.count), Self.transient)
        }
        guard status == SQLITE_OK else { throw ClipboardFailure.unavailable }
    }

    private func read(_ statement: OpaquePointer, column: Int32, limit: Int) throws -> Data {
        let length = Int(sqlite3_column_bytes(statement, column))
        guard (1 ... limit).contains(length), let bytes = sqlite3_column_blob(statement, column) else {
            throw ClipboardFailure.invalid
        }
        return Data(bytes: bytes, count: length)
    }

    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}
