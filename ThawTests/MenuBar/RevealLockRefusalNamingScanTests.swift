//
//  RevealLockRefusalNamingScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// #501: a refusal that names an item, an app or a group says what (`naming`), so the reveal lock screens it (MB-SEC-056,
/// 2.7). No test may show Layout's notice, so it's pinned in `Thaw/`'s source. R1: a naming maker is any function (`async`
/// and generic ones too) returning a `Refusal` with a parameter called `name(s)` or `…Name(s)`, found by its signature;
/// each call of one, matched by the maker's name and that parameter's label (or the first one if it has none), has
/// `.naming(` chained on it or on a bracket closing a group around it. R2: so has an interpolating `Refusal(` built
/// outside a maker; any other function returning a `Refusal` whose body interpolates and builds no such `Refusal(` is one
/// site. R4: a file is allowed exactly the sites it has. It reads text, not types, so it misses a name built elsewhere (the
/// menu move's `Refusal(title: text, …)`), `.init(`, `Self(` or a maker returning `Self`, and a convenience
/// `init(itemName:)`. HUDs and pills aren't scanned (R3, #501).
@Suite("Reveal lock: every refusal that names something says what, pinned in the source", .serialized, .scratchDefaults)
struct RevealLockRefusalNamingScanTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Each file allowed sites with no `.naming(` on them: exactly how many, why each is safe, and what pins one named later.
    static let allowed: [String: (count: Int, reason: String)] = [
        "Thaw/Panels/LayoutBar/LayoutBarFeedback.swift": (2, "a section's name and the menu arrow"),
        "Thaw/MenuBar/Control/OrganizeNow.swift": (3, "counts and the app's own name"),
        "Thaw/Items/Spacers/GroupFolders+Dissolve.swift": (1, "the app's own name"),
        "Thaw/Panels/LayoutBar/LayoutBarPaddingView.swift": (1, "the app's own icon, which stays in Visible"),
        "Thaw/Panels/LayoutEditor/LayoutDropCommit.swift": (1, "the app's own icon, which stays in Visible"),
        "Thaw/MenuBar/ArrivalTriage+Live.swift": (1, "Ask me's retitle copies the placement's target two lines on; ArrivalPlacementTests.answerRefusalWording"),
        "Thaw/Panels/LayoutBar/LayoutSelectionActions.swift": (1, "LayoutSelectionModel.refusal names its item itself; RefusalRevealLockTests.itemRefusals"),
        "Thaw/MenuBar/Control/MechanismPositionStore+Refusals.swift": (2, "named in a later statement, before it's posted; SwapBackRevealLockTests.swapWriteScopeRefusalsAreScreenedAtAnnouncementAndRender"),
    ]

    struct Maker: Hashable { let name, firstLabel, nameLabel: String }

    /// The index just past the bracket that closes the one at `open`.
    static func close(_ code: [Character], from open: Int) -> Int {
        var depth = 0
        return (open ..< code.count).first { index in
            if "([{".contains(code[index]) { depth += 1 } else if ")]}".contains(code[index]) { depth -= 1 }
            return depth == 0
        }.map { $0 + 1 } ?? code.count
    }

    /// Whether `.naming(` follows the call ending at `end`, past spaces and line breaks, or follows a bracket closing a group
    /// around it (a ternary or `??` named whole). A `,` or `;` beside it, or a `}` around it, means it isn't named.
    static func isNamed(_ code: [Character], after end: Int) -> Bool {
        var index = end
        while true {
            let next = code[index...].firstIndex { $0 != " " && $0 != "\n" } ?? code.count
            if [".naming(", "?.naming("].contains(where: { String(code[next...].prefix(9)).hasPrefix($0) }) { return true }
            var depth = 0, scan = next
            while scan < code.count {
                if "([{".contains(code[scan]) { depth += 1 } else if ")]}".contains(code[scan]) {
                    if depth == 0 { break }
                    depth -= 1
                } else if depth == 0, ",;".contains(code[scan]) { return false }
                scan += 1
            }
            guard scan < code.count, code[scan] != "}" else { return false }
            index = scan + 1
        }
    }

    /// The labels of what's between a call's or a signature's brackets, `_` for an unlabeled one, nested brackets dropped.
    static func labels(_ code: ArraySlice<Character>) -> [(outer: String, inner: String)] {
        var depth = 0
        let flat = String(code.dropFirst().dropLast().filter { character in
            if "([{".contains(character) { depth += 1 } else if ")]}".contains(character) { depth -= 1 } else { return depth == 0 }
            return false
        })
        return flat.split(separator: ",").map { part in
            part.prefixMatch(of: /\s*(\w+)(?:\s+(\w+))?\s*:/).map { (outer: String($0.1), inner: String($0.2 ?? $0.1)) } ?? (outer: "_", inner: "_")
        }
    }

    /// Matches of `pattern` in code, each ending at a bracket: where it starts, where its bracket is, and its first capture.
    static func calls(of pattern: String, in code: String) throws -> [(start: Int, open: Int, name: String)] {
        var last = (index: code.startIndex, offset: 0)
        let offset = { (index: String.Index) -> Int in
            last = (index, last.offset + code.distance(from: last.index, to: index))
            return last.offset
        }
        return try code.matches(of: Regex(pattern).wordBoundaryKind(.simple)).map { match in
            (offset(match.range.lowerBound), offset(match.range.upperBound) - 1, match.output.count > 1 ? String(match.output[1].substring ?? "") : "")
        }
    }

    /// Every naming maker in the stripped sources, and the bodies of each file's functions returning a `Refusal`, a maker's marked.
    static func makers(in sources: [String: [Character]]) throws -> (makers: Set<Maker>, bodies: [String: [(range: Range<Int>, names: Bool)]]) {
        var makers = Set<Maker>(), bodies: [String: [(range: Range<Int>, names: Bool)]] = [:]
        for (file, code) in sources {
            for (_, open, name) in try calls(of: #"\bfunc\s+(\w+)\s*(?:<[^>]*>)?\s*\("#, in: String(code)) {
                let shut = close(code, from: open)
                guard String(code[shut...].prefix(80)).prefixMatch(of: /\s*(async\s*)?(throws\s*)?->\s*(LayoutBarFeedbackCenter\.)?Refusal\??(?!\w)/) != nil,
                      let brace = code[shut...].firstIndex(of: "{") else { continue }
                let params = labels(code[open ..< shut])
                let named = params.first { [$0.outer, $0.inner].contains { $0.wholeMatch(of: /names?|\w*[a-z]Names?/) != nil } }
                if let named { makers.insert(Maker(name: name, firstLabel: params[0].outer, nameLabel: named.outer)) }
                bodies[file, default: []].append((brace ..< close(code, from: brace), named != nil))
            }
        }
        return (makers, bodies)
    }

    /// The sites in each file that name something with no `.naming(` on them: a naming maker's call (R1), an interpolating
    /// `Refusal(` outside a maker, and another function returning a `Refusal` that interpolates outside one (R2).
    static func sites(in files: [String: String]) throws -> [String: Int] {
        let strip = { (source: String) in Array(RevealLockSurfaceScanTests.stripped(source)) }
        let (makers, bodies) = try makers(in: files.filter { $0.value.contains("Refusal") }.mapValues(strip))
        let names = Set(makers.map(\.name)), interpolates = /""\s*\(/
        var found: [String: Int] = [:]
        for (file, source) in files where source.contains("Refusal") || names.contains(where: { source.contains($0) }) {
            let code = strip(source), text = String(code)
            var ends: Set<Int> = [], built: [Int] = []
            for (start, open, name) in try calls(of: #"\b(\#(names.joined(separator: "|")))\s*\("#, in: text) where String(code[max(0, start - 5) ..< start]) != "func " {
                let end = close(code, from: open), given = labels(code[open ..< end])
                let matches = { (maker: Maker) in maker.name == name && (maker.nameLabel == "_" ? given.first?.outer == maker.firstLabel : given.contains { $0.outer == maker.nameLabel }) }
                if makers.contains(where: matches) { ends.insert(end) }
            }
            for (start, open, _) in try calls(of: #"\bRefusal\s*\("#, in: text) where !(bodies[file] ?? []).contains(where: { $0.names && $0.range.contains(start) }) {
                let end = close(code, from: open)
                if String(code[open ..< end]).contains(interpolates) { ends.insert(end); built.append(start) }
            }
            let unnamed = ends.filter { !isNamed(code, after: $0) }.count + (bodies[file] ?? []).filter { body in
                !body.names && String(code[body.range]).contains(interpolates) && !built.contains { body.range.contains($0) }
            }.count
            if unnamed > 0 { found[file] = unnamed }
        }
        return found
    }

    @Test("Every refusal that names something says what, but the sites allowed by count")
    func everyNamingRefusalSaysWhat() throws {
        let enumerator = try #require(FileManager.default.enumerator(at: Self.root.appending(path: "Thaw"), includingPropertiesForKeys: nil))
        var files: [String: String] = [:]
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            files[String(file.standardizedFileURL.path.dropFirst(Self.root.standardizedFileURL.path.count + 1))] = try String(contentsOf: file, encoding: .utf8)
        }
        #expect(files.count > 1000, "the walk reached Thaw (\(files.count) files)")
        let found = try Self.sites(in: files)
        for (file, count) in found.sorted(by: { $0.key < $1.key }) {
            #expect(Self.allowed[file]?.count == count, "\(file) has \(count) refusal(s) that name something with no `.naming(`, allowed \(Self.allowed[file].map { "\($0.count) (\($0.reason))" } ?? "none")")
        }
        for file in Self.allowed.keys.sorted() where found[file] == nil {
            Issue.record("\(file) is allowed sites it no longer has: take its allowance out")
        }
    }

    @Test("The scan finds a naming maker by its signature, and counts its unnamed calls and interpolating refusals")
    func scanCountsWhatItShould() throws {
        let maker = """
        static func probe(
            itemName: String, section: Int
        ) -> LayoutBarFeedbackCenter.Refusal { Refusal(title: "\\(itemName)", message: "") }
        static func plain(count: Int) -> Refusal { Refusal(title: "", message: "") }
        static func hide<T>(section: T? = nil, itemName: String) async throws -> Refusal { Refusal(title: "", message: "") }
        """
        func count(_ call: String) throws -> Int { try Self.sites(in: ["m": maker, "c": call])["c"] ?? 0 }
        #expect(try Self.sites(in: ["m": maker]).isEmpty, "a maker's own body answers to its calls")
        #expect(try count("post(.probe(itemName: n, section: 1))") == 1)
        #expect(try count("post(.probe(itemName: n, section: 1).naming(items: [id]))") == 0)
        #expect(try count("post(\n  (c\n    ? A.probe(itemName: n, section: 1)\n    : B.probe(itemName: m, section: 2)).naming(items: [i])\n)") == 0)
        #expect(try count("post(c\n  ? A.probe(itemName: n, section: 1)\n  : B.probe(itemName: m, section: 2).naming(items: [i]))") == 1, "one branch")
        #expect(try count("post([A.probe(itemName: a, section: 1), B.probe(itemName: b, section: 2).naming(items: [y])])") == 1, "a list's last")
        #expect(try count("post(A.probe(itemName: n, section: 1)\n  // what it names\n\n  .naming(items: [i]))") == 0, "past a comment")
        #expect(try count("let r = Self.probe(itemName: n, section: 1)\npost(r.naming(items: [id]))") == 1, "a later statement")
        #expect(try count("post(try await .hide(itemName: n))") == 1, "an async, generic maker whose first parameter has a default")
        #expect(try count("post(.probe(section: 1)); throw E.probe(a, b); post(.plain(count: 2))") == 0, "other calls")
        #expect(try count("post(LayoutBarFeedbackCenter.Refusal(title: String(localized: \"a \\(n)\"), message: m))") == 1)
        #expect(try count("post(Refusal(title: \"a\", message: m)) // probe(itemName: n, section: 1)") == 0)
        #expect(try count("post(Refusal(title: \"\"\"\n  a \\(n)\n  \"\"\", message: m))") == 1, "a multi-line string")
        #expect(try count("static func locked(_ f: Item) -> Refusal {\n  let title = \"\\(f.name)\"\n  return Refusal(title: title, message: \"\")\n}") == 1)
    }
}
