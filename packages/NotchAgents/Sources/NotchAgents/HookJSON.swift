//
//  HookJSON.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Byte ranges let the editor leave other settings, whitespace, escaped keys,
/// comments inside strings and number spellings exactly as it found them.
struct HookJSON {
    enum Kind {
        case object, array, scalar
    }

    struct Node {
        let kind: Kind
        let key: String?
        let start: Int
        let value: Range<Int>
        let children: [Node]

        subscript(key: String) -> Node? {
            children.first { $0.key == key }
        }

        func inserting(_ entry: String, in bytes: Data) -> Data {
            let at = children.last?.value.upperBound ?? value.lowerBound + 1
            var result = bytes
            result.insert(contentsOf: ((children.isEmpty ? "" : ",") + entry).utf8, at: at)
            return result
        }

        func removing(_ node: Node, in bytes: Data) throws -> Data {
            guard let index = children.firstIndex(where: { $0.start == node.start }) else { throw HookProblem.modified }
            let lower = index == 0 ? node.start : children[index - 1].value.upperBound
            let upper = index == 0 && children.count > 1 ? children[1].start : node.value.upperBound
            var result = bytes
            result.removeSubrange(lower ..< upper)
            return result
        }
    }

    let root: Node
    let data: Data

    init(_ data: Data) throws {
        guard data.count <= 1 << 20 else { throw HookProblem.tooLarge }
        guard String(data: data, encoding: .utf8) != nil,
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { throw HookProblem.invalidJSON }
        var reader = Reader(bytes: Array(data))
        let root = try reader.read(depth: 1, key: nil, start: 0)
        guard reader.peek() == nil, root.kind == .object else { throw HookProblem.invalidJSON }
        if let hooks = root["hooks"] {
            guard hooks.kind == .object, hooks.children.allSatisfy({ $0.kind == .array }) else { throw HookProblem.invalidJSON }
        }
        self.root = root
        self.data = data
    }

    private struct Reader {
        let bytes: [UInt8]
        var pos = 0

        mutating func peek() -> UInt8? {
            while pos < bytes.count, [9, 10, 13, 32].contains(bytes[pos]) { pos += 1 }
            return pos < bytes.count ? bytes[pos] : nil
        }

        mutating func stringEnd() throws {
            guard peek() == 34 else { throw HookProblem.invalidJSON }
            pos += 1
            while pos < bytes.count {
                let byte = bytes[pos]
                pos += 1
                if byte == 34 { return }
                if byte == 92 { pos += 1 }
            }
            throw HookProblem.invalidJSON
        }

        mutating func read(depth: Int, key: String?, start: Int) throws -> Node {
            guard depth <= 32, let byte = peek() else { throw HookProblem.invalidJSON }
            let begin = pos
            var kind = Kind.scalar
            var children: [Node] = []
            if byte == 123 || byte == 91 {
                kind = byte == 123 ? .object : .array
                pos += 1
                children = try readChildren(depth: depth, object: byte == 123)
            } else if byte == 34 {
                try stringEnd()
            } else {
                while pos < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[pos]) { pos += 1 }
                guard pos > begin else { throw HookProblem.invalidJSON }
            }
            return Node(kind: kind, key: key, start: start, value: begin ..< pos, children: children)
        }

        mutating func readChildren(depth: Int, object: Bool) throws -> [Node] {
            var children: [Node] = []
            var keys = Set<String>()
            let end: UInt8 = object ? 125 : 93
            while peek() != end {
                let start = pos
                var key: String?
                if object {
                    try stringEnd()
                    guard let name = try? JSONDecoder().decode(String.self, from: Data(bytes[start ..< pos])),
                          keys.insert(name).inserted, peek() == 58 else { throw HookProblem.invalidJSON }
                    key = name
                    pos += 1
                }
                try children.append(read(depth: depth + 1, key: key, start: start))
                if peek() == end { break }
                guard peek() == 44 else { throw HookProblem.invalidJSON }
                pos += 1
                guard peek() != end else { throw HookProblem.invalidJSON }
            }
            pos += 1
            return children
        }
    }
}
