//
//  SpaceEventHandlerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import MenuBarModel
import os
import Testing

/// #523: the window server's Space callback calls a handler kept in a lock. Kept as a bare function, every read wrapped it
/// in one more pair of thunks, until an event's call overflowed the main thread's stack. These tests deliver events as the
/// callback does and never register with the window server.
@Suite("The window server's Space event handler (#523)", .serialized, .scratchDefaults)
struct SpaceEventHandlerTests {
    // The delivery tests are synchronous on the main actor: install, deliver and restore in one turn, so a real window
    // server event, which arrives on the main queue, can't land between them (#528 S1).

    @MainActor
    @Test("A handler's call depth stays the same however many events it has handled")
    func depthStaysFlat() {
        let depths = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let previous = Bridging.installSpaceEventHandler(Bridging.SpaceEventHandler { _ in
            let depth = Thread.callStackReturnAddresses.count
            depths.withLock { $0.append(depth) }
        })
        defer { Bridging.installSpaceEventHandler(previous) }

        for _ in 0 ..< 1000 {
            Bridging.deliverSpaceEvent(1401)
        }

        let seen = depths.withLock { $0 }
        #expect(seen.count == 1000, "every event reaches the handler (M4)")
        #expect((seen.first ?? 0) > 0, "the stack is sampled")
        #expect(seen.last == seen.first, "M1: \(seen.first ?? -1) frames at the first call, \(seen.last ?? -1) at the last")
    }

    @MainActor
    @Test("Only the window server's Space ids reach the handler, as their event")
    func idsReachTheHandlerAsTheirEvent() {
        let events = OSAllocatedUnfairLock<[WindowServerSpaceEvent]>(initialState: [])
        let previous = Bridging.installSpaceEventHandler(Bridging.SpaceEventHandler { event in
            events.withLock { $0.append(event) }
        })
        defer { Bridging.installSpaceEventHandler(previous) }

        for eventID: UInt32 in [1329, 1401, 818, 828, 1322, 0, 9999] {
            Bridging.deliverSpaceEvent(eventID)
        }

        let expected: [WindowServerSpaceEvent] = [.activeSpaceChanged, .activeSpaceChanged, .spacesChanged, .spacesChanged, .spacesChanged]
        #expect(events.withLock { $0 } == expected, "M2, M4")
    }

    @Test("No lock's state is a function type, which would gain a pair of thunks at every access")
    func noLockHoldsAFunction() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let packages = root.appending(path: "packages")
        let folders = try [root.appending(path: "Thaw")]
            + FileManager.default.contentsOfDirectory(atPath: packages.path).map { packages.appending(path: $0).appending(path: "Sources") }
        var files: [(name: String, code: String)] = []
        for folder in folders {
            guard let urls = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in urls where url.pathExtension == "swift" {
                try files.append((url.lastPathComponent, RevealLockSurfaceScanTests.stripped(String(contentsOf: url, encoding: .utf8))))
            }
        }
        let aliases = files.reduce(into: [String: [String]]()) { all, file in
            all.merge(LockStateScan.aliases(in: file.code)) { $0 + $1 }
        }
        var states: [String: [String]] = [:]
        for file in files {
            let found = LockStateScan.states(in: file.code)
            if !found.isEmpty { states[file.name, default: []] += found }
        }

        let functions = states.mapValues { $0.filter { LockStateScan.isFunction($0, aliases: aliases) } }.filter { !$0.value.isEmpty }
        #expect(functions.isEmpty, "M1, M3: \(functions)")
        #expect(states["Bridging+SpaceEvents.swift"]?.contains("SpaceEventHandler?") == true, "the scan reads the Space handler's lock")
        #expect(states["ModuleHost+Environment.swift"]?.contains("OwnershipAssertionFailureHook?") == true, "and the module hook's")
    }

    @Test("The lock scan flags function state in each spelling it reads, and not a container of functions")
    func scanReadsEachSpelling() {
        let aliases = LockStateScan.aliases(in: "typealias Handler = @Sendable () -> Void\ntypealias Count = Int")
        let cases: [(code: String, isFunction: Bool)] = [
            ("Mutex<(@Sendable (Int) -> Void)?>(nil)", true),
            ("Mutex<Handler?>(nil)", true),
            ("OSAllocatedUnfairLock(initialState: nil as Handler?)", true),
            ("OSAllocatedUnfairLock<Optional<(@Sendable (String) -> Void)?>>(initialState: nil)", true),
            ("Mutex<[@Sendable () -> Void]>([])", false),
            ("Mutex<SpaceEventHandler?>(nil)", false),
            ("OSAllocatedUnfairLock(initialState: 0 as Count)", false),
        ]
        for (code, isFunction) in cases {
            let states = LockStateScan.states(in: code)
            #expect(states.count == 1, "\(code) has one state: \(states)")
            #expect(states.contains { LockStateScan.isFunction($0, aliases: aliases) } == isFunction, "\(code)")
        }
    }
}

/// Reads the state type of each `Mutex` and `OSAllocatedUnfairLock` in code whose comments and strings are blanked. It reads
/// two spellings: a type argument, wherever it's written (`Mutex<T>(…)`, `let lock: OSAllocatedUnfairLock<T>`), and a typed
/// initializer (`Mutex(… as T)`, `OSAllocatedUnfairLock(initialState: … as T)`). T is function state when, through `?`, `!`,
/// `Optional<…>` and parentheses, it is a function type or a one-line `typealias` of one in the scanned files. A container
/// of functions (`[() -> Void]`) isn't: copying it doesn't reabstract its elements. A state left to inference from an
/// untyped value isn't read.
private enum LockStateScan {
    /// Each lock's state type, as written: every `Mutex` first, then every `OSAllocatedUnfairLock`.
    static func states(in code: String) -> [String] {
        var states: [String] = []
        for lock in ["Mutex", "OSAllocatedUnfairLock"] {
            var rest = code[...]
            while let found = rest.range(of: lock) {
                let before = found.lowerBound == rest.startIndex ? " " : rest[rest.index(before: found.lowerBound)]
                rest = rest[found.upperBound...]
                // A whole name, not the end of a longer one.
                guard !(before.isLetter || before.isNumber || before == "_") else { continue }
                if rest.first == "<", let argument = balanced(rest, open: "<", close: ">") {
                    states.append(argument)
                } else if rest.first == "(", let arguments = balanced(rest, open: "(", close: ")"),
                          let cast = arguments.range(of: " as ", options: .backwards) {
                    states.append(arguments[cast.upperBound...].trimmingCharacters(in: .whitespaces))
                }
            }
        }
        return states
    }

    /// Every one-line, non-generic `typealias Name = …` in code, by name.
    static func aliases(in code: String) -> [String: [String]] {
        var aliases: [String: [String]] = [:]
        for line in code.split(separator: "\n") {
            guard let keyword = line.range(of: "typealias "), let equals = line[keyword.upperBound...].firstIndex(of: "=") else { continue }
            let name = line[keyword.upperBound ..< equals].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
            aliases[name, default: []].append(line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
        }
        return aliases
    }

    /// Whether type, through optional layers and parentheses, is a function type, or an alias of one.
    static func isFunction(_ type: String, aliases: [String: [String]], depth: Int = 0) -> Bool {
        var type = type.trimmingCharacters(in: .whitespaces)
        while true {
            if type.hasSuffix("?") || type.hasSuffix("!") {
                type.removeLast()
            } else if type.hasPrefix("Optional<"), type.hasSuffix(">") {
                type = String(type.dropFirst("Optional<".count).dropLast())
            } else if type.hasPrefix("("), let inner = balanced(type[...], open: "(", close: ")"), inner.count + 2 == type.count {
                type = inner
            } else {
                break
            }
            type = type.trimmingCharacters(in: .whitespaces)
        }
        // Attributes and `sending` come before a function type's parameters.
        while type.hasPrefix("@") || type.hasPrefix("sending ") {
            type = String(type.drop { !$0.isWhitespace }).trimmingCharacters(in: .whitespaces)
        }
        if type.hasPrefix("("), let parameters = balanced(type[...], open: "(", close: ")") {
            let after = type.dropFirst(parameters.count + 2).trimmingCharacters(in: .whitespaces)
            return ["->", "async", "throws", "rethrows"].contains { after.hasPrefix($0) }
        }
        guard depth < 8, let targets = aliases[type] else { return false }
        return targets.contains { isFunction($0, aliases: aliases, depth: depth + 1) }
    }

    /// The text between rest's first character, open, and its matching close. An arrow's `>` doesn't close.
    private static func balanced(_ rest: Substring, open: Character, close: Character) -> String? {
        var depth = 0
        var index = rest.startIndex
        while index < rest.endIndex {
            let character = rest[index]
            if character == open {
                depth += 1
            } else if character == close, !(close == ">" && index > rest.startIndex && rest[rest.index(before: index)] == "-") {
                depth -= 1
                if depth == 0 { return String(rest[rest.index(after: rest.startIndex) ..< index]) }
            }
            index = rest.index(after: index)
        }
        return nil
    }
}
