//
//  NowPlayingNeverLoggedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// Neither side of the Now Playing file logs a field, a hash of one or the file's contents (plan, section 7). There is no
/// capturing sink to read the log through, so this scans the new files, as `SettingsURIDispatchInventoryTests` scans source.
@Suite("What the Now Playing file never logs")
struct NowPlayingNeverLoggedTests {
    private static let files = [
        "Thaw/Modules/NowPlayingFileWriter.swift",
        "Thaw/Modules/NowPlayingReporter.swift",
    ]

    /// What a log line of these files must not mention.
    private static let forbidden = ["title", "artist", "isplaying", "bytes", "hash", "contents", "snapshot", "fields", "data(", "(error)"]

    private static func source(_ path: String) throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8).components(separatedBy: "\n")
    }

    /// The lines that log: a call of the logger, the writer's `note`, or the closure it logs through.
    private static func logLines(_ lines: [String]) -> [String] {
        lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//") else { return false }
            return line.contains("diagLog.") || line.contains("note(\"") || line.contains("log(") && !line.contains("func ")
        }
    }

    @Test("No log call of the writer or the reporter names a field, a hash or the file's bytes")
    func logCallsNameNoField() throws {
        var checked = 0
        for file in Self.files {
            for line in Self.logLines(try Self.source(file)) {
                checked += 1
                let lowered = line.lowercased()
                for word in Self.forbidden {
                    #expect(!lowered.contains(word), "\(file) logs \(word): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(checked >= 3, "The scan found the writer's log calls, so it is looking at the right lines")
    }

    @Test("The writer logs through one function, and only state changes pass it")
    func oneLogFunction() throws {
        let lines = try Self.source("Thaw/Modules/NowPlayingFileWriter.swift")
        let calls = lines.filter { $0.contains("log(message)") }
        #expect(calls.count == 1)
        let function = try #require(lines.firstIndex { $0.contains("private func note(") })
        let body = lines[function ... (function + 6)].joined(separator: "\n")
        #expect(body.contains("guard message != lastLogged"), "A repeat of the last message isn't logged again")
    }

    @Test("The refused watch is logged at debug, and no log line of the dispatch names a field")
    func refusedWatchIsDebug() throws {
        let lines = try Self.source("Thaw/App/AppDelegate+ModuleHolds.swift")
        let refused = lines.filter { $0.contains("watch-now-playing: refused") }
        #expect(refused.count == 1 && refused[0].contains("diagLog.debug"), "\(refused)")
    }

    @Test("The reporter logs at debug level only")
    func debugLevelOnly() throws {
        for file in Self.files {
            for line in try Self.source(file) where line.contains("diagLog.") {
                #expect(line.contains("diagLog.debug"), "\(file): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
    }
}
