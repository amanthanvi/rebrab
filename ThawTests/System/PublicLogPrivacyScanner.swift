//
//  PublicLogPrivacyScanner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//

import Foundation

/// Violation category reported by `PublicLogPrivacyScanner`.
nonisolated enum PublicLogPrivacyViolationKind: String, Sendable, Equatable {
    case unbalancedCall = "unbalanced-call"
    case nonLiteralMessage = "non-literal-message"
    case disallowedInterpolation = "disallowed-interpolation"
}

/// One public-log privacy violation found in Swift source code.
nonisolated struct PublicLogPrivacyViolation: Sendable, Equatable, CustomStringConvertible {
    let file: String
    let line: Int
    let receiver: String
    let kind: PublicLogPrivacyViolationKind
    let detail: String
    let sourceLine: String

    /// Line-number-independent key within `file` so fixing one leak and adding another cannot cancel out.
    var baselineEntryKey: String {
        "\(kind.rawValue) | \(detail) | \(sourceLine)"
    }

    var description: String {
        "\(file):\(line): [\(kind.rawValue)] \(receiver): \(detail)"
    }
}

/// Result of comparing per-file multiset baseline entries against actual violations.
nonisolated struct PublicLogPrivacyBaselineDiff: Sendable, Equatable {
    let regressions: [String]
    let staleEntries: [String]
}

/// Summary of scanning one Swift source string for public-log privacy violations.
nonisolated struct PublicLogPrivacyScanResult: Sendable {
    let callCount: Int
    let violations: [PublicLogPrivacyViolation]
}

/// String- and comment-aware allowlist scanner for unified-log calls across `Thaw/` and `packages/*/Sources`.
///
/// Every `(?:\b\w*[Ll]og(?:ger)?|\bDiagLog\([^()]*\)|\b(?:os\.)?Logger\([^()]*\))\??\.(debug|info|notice|warning|error|fault)(...)`
/// call (including inside forwarding closures) is inspected:
/// - Unbalanced calls fail loudly as `.unbalancedCall` (never silently dropped).
/// - Non-literal message arguments fail as `.nonLiteralMessage` unless the entire argument is one of
///   the audited summary helpers (`planLogSummary`, `writeSummary`, `removedKeptSummary`).
/// - Interpolations in detailed file logs (`DiagLog`), unknown loggers and public `os.Logger`
///   arguments must match the whole-expression allowlist: counts, Bools, numbers, named
///   safe enum `.rawValue`s, literal-only ternaries, or whole calls to audited token helpers.
nonisolated enum PublicLogPrivacyScanner {
    fileprivate struct StringContext {
        let hashes: Int
        let isMultiline: Bool
        var interpolationParenDepth: Int = 0
        var inInterpolation: Bool = false
    }

    private static let allowedMessageHelpers: Set<String> = [
        "planLogSummary",
        "writeSummary",
        "removedKeptSummary",
        "assignmentLogSummary",
    ]

    private static let allowedInterpolationHelpers: Set<String> = [
        "errorCode",
        "errorSummary",
        "writeSummary",
        "removedKeptSummary",
        "unnamedRefusalLogToken",
        "planLogSummary",
        "allowlistedKeyToken",
        "allowlistedGetKeyToken",
        "admissionStopLogCode",
        "gateRefusalLogToken",
        "moveOutcomeToken",
        "activationOutcomeToken",
        "moduleLogToken",
        "verificationRefusalLogToken",
    ]

    private static let allowedEnumRawValueBases: Set<String> = [
        "NSApp.activationPolicy()",
        "appearance",
        "strategy",
        "operation",
        "outcome",
        "route.access",
        "access",
        "section",
        "mergedSection",
        "command?.section",
        "before.0",
        "before.1",
    ]

    private static let allowedSectionLogStringBases: Set<String> = [
        "section",
        "sourceSection",
        "destinationSection",
        "targetSection",
        "menuBarSection",
    ]

    private static let allowedNumericIdentifiers: Set<String> = [
        "ProcessInfo.processInfo.systemUptime",
        "errno",
        "doubleValue",
        "clampedDouble",
        "minDouble",
        "maxDouble",
    ]

    private static let allowedBoolIdentifiers: Set<String> = [
        "true",
        "false",
        "boolValue",
        "previousBool",
        "updatedBool",
    ]

    // MARK: - Repository discovery

    /// Returns sorted POSIX relative paths for all `.swift` files in `Thaw/` and `packages/*/Sources/`.
    static func repositorySourceFiles(in root: URL) throws -> [String] {
        let fm = FileManager.default
        var roots: [URL] = [root.appendingPathComponent("Thaw")]
        let packagesDir = root.appendingPathComponent("packages")
        if let entries = try? fm.contentsOfDirectory(
            at: packagesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for pkg in entries {
                let sources = pkg.appendingPathComponent("Sources")
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: sources.path, isDirectory: &isDir), isDir.boolValue {
                    roots.append(sources)
                }
            }
        }

        let rootPrefix = root.standardizedFileURL.path + "/"
        var relativePaths: [String] = []
        for dir in roots {
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                let fullPath = fileURL.standardizedFileURL.path
                if fullPath.hasPrefix(rootPrefix) {
                    relativePaths.append(String(fullPath.dropFirst(rootPrefix.count)))
                }
            }
        }
        return relativePaths.sorted()
    }

    // MARK: - Scanning entry point

    /// Scans one Swift source string and returns all log calls counted and violations found.
    static func scan(source: String, file: String = "<snippet>") -> PublicLogPrivacyScanResult {
        let originalLines = splitSourceLines(source)
        let cleaned = strippingComments(source)
        let osLoggers = osLoggerReceivers(in: cleaned)
        let bytes = Array(cleaned.utf8)
        let lineStarts = computeLineStarts(bytes)

        let callPattern = #"(?:\b([A-Za-z_]\w*[Ll]og(?:ger)?|[Ll]og(?:ger)?)|\b(DiagLog\([^()]*\))|\b((?:os\.)?Logger\([^()]*\)))\??\.(debug|info|notice|warning|error|fault)\s*\("#
        guard let regex = try? NSRegularExpression(pattern: callPattern) else {
            return PublicLogPrivacyScanResult(callCount: 0, violations: [])
        }
        let nsRange = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
        let matches = regex.matches(in: cleaned, range: nsRange)

        var callCount = 0
        var violations: [PublicLogPrivacyViolation] = []
        for match in matches {
            guard let fullRange = Range(match.range, in: cleaned) else { continue }
            let receiver: String
            let isOSLogger: Bool
            if let r = Range(match.range(at: 1), in: cleaned) {
                receiver = String(cleaned[r])
                let lower = receiver.lowercased()
                if lower.hasSuffix("dialog") || lower.hasSuffix("catalog") {
                    continue
                }
                isOSLogger = osLoggers.contains(receiver)
            } else if let r = Range(match.range(at: 2), in: cleaned) {
                receiver = String(cleaned[r])
                isOSLogger = false
            } else if let r = Range(match.range(at: 3), in: cleaned) {
                receiver = String(cleaned[r])
                isOSLogger = true
            } else {
                continue
            }
            callCount += 1
            let openParenOffset = cleaned.utf8.distance(
                from: cleaned.startIndex,
                to: cleaned.index(before: fullRange.upperBound)
            )
            let callLine = lineNumber(forByteOffset: openParenOffset, lineStarts: lineStarts)

            guard let closeParenOffset = matchBalancedParenthesis(in: bytes, openAt: openParenOffset) else {
                violations.append(
                    PublicLogPrivacyViolation(
                        file: file,
                        line: callLine,
                        receiver: receiver,
                        kind: .unbalancedCall,
                        detail: "unbalanced parenthesis or unclosed string in log call",
                        sourceLine: trimmedSourceLine(at: callLine, in: originalLines)
                    )
                )
                continue
            }

            let innerBytes = Array(bytes[(openParenOffset + 1) ..< closeParenOffset])
            let argViolations = inspectCallArguments(
                innerBytes,
                baseOffset: openParenOffset + 1,
                lineStarts: lineStarts,
                originalLines: originalLines,
                file: file,
                receiver: receiver,
                isOSLogger: isOSLogger
            )
            violations.append(contentsOf: argViolations)
        }

        return PublicLogPrivacyScanResult(callCount: callCount, violations: violations)
    }

    /// Compares per-file violation entry multisets against a baseline dictionary `[file: [baselineEntryKey]]`.
    static func compareBaseline(
        baseline: [String: [String]],
        actual: [String: [String]]
    ) -> PublicLogPrivacyBaselineDiff {
        var regressions: [String] = []
        var staleEntries: [String] = []

        let allFiles = Set(baseline.keys).union(actual.keys).sorted()
        for file in allFiles {
            let baseList = baseline[file] ?? []
            let actualList = actual[file] ?? []
            if baseline[file] != nil, baseList.isEmpty {
                staleEntries.append("\(file): empty baseline array; remove from .public-log-privacy.baseline")
            }

            var baseCounts: [String: Int] = [:]
            for key in baseList { baseCounts[key, default: 0] += 1 }
            var actualCounts: [String: Int] = [:]
            for key in actualList { actualCounts[key, default: 0] += 1 }

            let allKeys = Set(baseCounts.keys).union(actualCounts.keys).sorted()
            for key in allKeys {
                let expected = baseCounts[key] ?? 0
                let found = actualCounts[key] ?? 0
                if found > expected {
                    regressions.append("\(file): +\(found - expected) new violation(s): \(key)")
                } else if found < expected {
                    staleEntries.append("\(file): -\(expected - found) resolved baseline entry(ies): \(key)")
                }
            }
        }
        return PublicLogPrivacyBaselineDiff(regressions: regressions, staleEntries: staleEntries)
    }

    // MARK: - Comment stripping & receiver detection

    /// Replaces `//` and nested `/* ... */` comments outside string literals with spaces, preserving `\n`.
    static func strippingComments(_ source: String) -> String {
        var bytes = Array(source.utf8)
        var i = 0
        var stack: [StringContext] = []

        while i < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let escapeAdvance = advanceInsideString(bytes, at: i, context: &top) {
                    stack[stack.count - 1] = top
                    i = escapeAdvance
                    continue
                }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) {
                    stack.removeLast()
                    i = closeEnd
                    continue
                }
                i += 1
                continue
            }

            // Code mode (top-level or inside string interpolation).
            if bytes[i] == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x2F { // //
                while i < bytes.count, bytes[i] != 0x0A {
                    bytes[i] = 0x20
                    i += 1
                }
                continue
            }
            if bytes[i] == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x2A { // /*
                i = blankBlockComment(&bytes, start: i)
                continue
            }
            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) {
                stack.append(ctx)
                i = endOffset
                continue
            }
            if var top = stack.last, top.inInterpolation {
                if bytes[i] == 0x28 { // (
                    top.interpolationParenDepth += 1
                    stack[stack.count - 1] = top
                } else if bytes[i] == 0x29 { // )
                    top.interpolationParenDepth -= 1
                    if top.interpolationParenDepth == 0 {
                        top.inInterpolation = false
                    }
                    stack[stack.count - 1] = top
                }
            }
            i += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Identifies receivers in `cleaned` that are Apple `os.Logger` instances (private by default).
    static func osLoggerReceivers(in cleaned: String) -> Set<String> {
        var names: Set<String> = ["osLog", "osLogger"]
        let patterns = [
            #"\b(?:let|var)\s+([A-Za-z_]\w*)\s*(?::\s*(?:os\.)?Logger\b)?\s*=\s*(?:os\.)?Logger\s*\("#,
            #"\b([A-Za-z_]\w*)\s*:\s*(?:os\.)?Logger\b"#,
        ]
        let nsRange = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: cleaned, range: nsRange) {
                if let range = Range(match.range(at: 1), in: cleaned) {
                    names.insert(String(cleaned[range]))
                }
            }
        }
        return names
    }

    // MARK: - Call argument and string literal inspection

    private static func inspectCallArguments(
        _ innerBytes: [UInt8],
        baseOffset: Int,
        lineStarts: [Int],
        originalLines: [String],
        file: String,
        receiver: String,
        isOSLogger: Bool
    ) -> [PublicLogPrivacyViolation] {
        let firstArgRange = firstTopLevelArgumentRange(in: innerBytes)
        let trimmed = trimWhitespaceRange(innerBytes, range: firstArgRange)
        let argLine = lineNumber(forByteOffset: baseOffset + trimmed.lowerBound, lineStarts: lineStarts)
        let argString = String(decoding: innerBytes[trimmed], as: UTF8.self)

        guard !argString.isEmpty else {
            return [
                PublicLogPrivacyViolation(
                    file: file,
                    line: argLine,
                    receiver: receiver,
                    kind: .nonLiteralMessage,
                    detail: "empty log message argument",
                    sourceLine: trimmedSourceLine(at: argLine, in: originalLines)
                ),
            ]
        }

        // Check if the entire first argument is a single string literal.
        let argBytes = Array(innerBytes[trimmed])
        if let (ctx, openEnd) = matchStringOpen(argBytes, at: 0) {
            let extraction = extractLiteralInterpolations(
                in: argBytes,
                bodyStart: openEnd,
                hashes: ctx.hashes,
                isMultiline: ctx.isMultiline
            )
            switch extraction {
            case .unbalanced:
                return [
                    PublicLogPrivacyViolation(
                        file: file,
                        line: argLine,
                        receiver: receiver,
                        kind: .unbalancedCall,
                        detail: "unbalanced interpolation or unclosed string literal",
                        sourceLine: trimmedSourceLine(at: argLine, in: originalLines)
                    ),
                ]
            case let .parsed(endOffset, items):
                // If tokens follow the literal (e.g. "prefix " + secret), reject as non-literal.
                guard endOffset == argBytes.count else {
                    return [
                        PublicLogPrivacyViolation(
                            file: file,
                            line: argLine,
                            receiver: receiver,
                            kind: .nonLiteralMessage,
                            detail: "message argument is not a single string literal: \(truncated(argString))",
                            sourceLine: trimmedSourceLine(at: argLine, in: originalLines)
                        ),
                    ]
                }
                return inspectInterpolations(
                    items,
                    argBytes: argBytes,
                    argBaseOffset: baseOffset + trimmed.lowerBound,
                    lineStarts: lineStarts,
                    originalLines: originalLines,
                    file: file,
                    receiver: receiver,
                    isOSLogger: isOSLogger
                )
            }
        }

        // Non-literal message argument: only whole calls to audited summary helpers are allowed.
        if isWholeCall(argString, allowedNames: allowedMessageHelpers) {
            return []
        }

        return [
            PublicLogPrivacyViolation(
                file: file,
                line: argLine,
                receiver: receiver,
                kind: .nonLiteralMessage,
                detail: "non-literal log message argument: \(truncated(argString))",
                sourceLine: trimmedSourceLine(at: argLine, in: originalLines)
            ),
        ]
    }

    private static func inspectInterpolations(
        _ items: [Range<Int>],
        argBytes: [UInt8],
        argBaseOffset: Int,
        lineStarts: [Int],
        originalLines: [String],
        file: String,
        receiver: String,
        isOSLogger: Bool
    ) -> [PublicLogPrivacyViolation] {
        var violations: [PublicLogPrivacyViolation] = []
        for itemRange in items {
            let raw = String(decoding: argBytes[itemRange], as: UTF8.self)
            let parts = splitTopLevelCommas(raw)
            let core = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trailingArgs = parts.dropFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

            let isPublic: Bool
            if isOSLogger {
                isPublic = trailingArgs.contains { isPrivacyArgument($0, level: "public") }
            } else {
                isPublic = !trailingArgs.contains { isPrivacyArgument($0, level: "private") }
            }
            guard isPublic else { continue }

            if !isAllowedPublicInterpolation(core) {
                let line = lineNumber(forByteOffset: argBaseOffset + itemRange.lowerBound, lineStarts: lineStarts)
                violations.append(
                    PublicLogPrivacyViolation(
                        file: file,
                        line: line,
                        receiver: receiver,
                        kind: .disallowedInterpolation,
                        detail: "\\(\(raw.trimmingCharacters(in: .whitespacesAndNewlines)))",
                        sourceLine: trimmedSourceLine(at: line, in: originalLines)
                    )
                )
            }
        }
        return violations
    }

    // MARK: - Strict whole-expression allowlist

    /// Returns true iff the entire trimmed expression is provably safe for public unified logs.
    static func isAllowedPublicInterpolation(_ rawExpression: String) -> Bool {
        let expr = stripBalancedOuterParens(rawExpression.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !expr.isEmpty else { return false }

        if isLiteralOnlyTernary(expr) { return true }
        if isWholeCall(expr, allowedNames: allowedInterpolationHelpers) { return true }
        if isQualifiedLogTokenCall(expr) { return true }
        if isAllowedTokenProperty(expr) { return true }
        if isAllowedEnumRawValue(expr) { return true }
        if isAllowedBoolExpression(expr) { return true }
        if isAllowedCountOrNumberExpression(expr) { return true }
        return false
    }

    private static func isQualifiedLogTokenCall(_ expr: String) -> Bool {
        guard expr.hasPrefix("ReducedModeURLCommand.logToken(") else { return false }
        let bytes = Array(expr.utf8)
        let openIndex = "ReducedModeURLCommand.logToken".utf8.count
        return matchBalancedParenthesis(in: bytes, openAt: openIndex) == bytes.count - 1
    }

    private static func isAllowedTokenProperty(_ expr: String) -> Bool {
        if expr == "scope.logDescription" || expr == "error.code" {
            return true
        }
        if expr.hasSuffix(".logToken") {
            return isSimpleMemberChain(String(expr.dropLast(".logToken".count)))
        }
        if expr.hasSuffix(".logLabel") {
            return isSimpleMemberChain(String(expr.dropLast(".logLabel".count)))
        }
        if expr.hasSuffix(".logString") {
            let base = String(expr.dropLast(".logString".count))
            return allowedSectionLogStringBases.contains(base)
        }
        return false
    }

    private static func isAllowedEnumRawValue(_ expr: String) -> Bool {
        var core = expr
        if let (lhs, rhs) = splitTopLevelNilCoalescing(expr) {
            guard isPlainStringLiteral(rhs) else { return false }
            core = lhs
        }
        let base: String
        if core.hasSuffix("?.rawValue") {
            base = String(core.dropLast("?.rawValue".count))
        } else if core.hasSuffix(".rawValue") {
            base = String(core.dropLast(".rawValue".count))
        } else {
            return false
        }
        return allowedEnumRawValueBases.contains(base)
    }

    private static func isLiteralOnlyTernary(_ expr: String) -> Bool {
        guard let (_, trueBranch, falseBranch) = splitTopLevelTernary(expr) else {
            return false
        }
        let cleanTrue = stripBalancedOuterParens(trueBranch)
        let cleanFalse = stripBalancedOuterParens(falseBranch)
        let trueOK = isPlainStringLiteral(cleanTrue) || isLiteralOnlyTernary(cleanTrue)
        let falseOK = isPlainStringLiteral(cleanFalse) || isLiteralOnlyTernary(cleanFalse)
        return trueOK && falseOK
    }

    private static func isAllowedBoolExpression(_ expr: String) -> Bool {
        if allowedBoolIdentifiers.contains(expr) { return true }
        if expr.hasPrefix("!") {
            let inner = stripBalancedOuterParens(String(expr.dropFirst()).trimmingCharacters(in: .whitespaces))
            return !inner.isEmpty && isAllowedBoolExpression(inner)
        }
        if let (lhs, rhs) = splitTopLevelEquality(expr) {
            return isSimpleComparisonOperand(lhs) && isSimpleComparisonOperand(rhs)
        }
        return matchesRegex(expr, pattern: #"^(?:[A-Za-z_]\w*\??\.)*(?:is|has|was|did|can|should)[A-Z]\w*$"#)
    }

    private static func isAllowedCountOrNumberExpression(_ expr: String) -> Bool {
        if let (lhs, rhs) = splitTopLevelNilCoalescing(expr) {
            return isAllowedCountOrNumberAtom(lhs) && isNumericLiteral(rhs)
        }
        let terms = splitTopLevelAdditive(expr)
        guard !terms.isEmpty else { return false }
        return terms.allSatisfy { isAllowedCountOrNumberAtom($0) }
    }

    private static func isAllowedCountOrNumberAtom(_ raw: String) -> Bool {
        let atom = stripBalancedOuterParens(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !atom.isEmpty else { return false }
        if isNumericLiteral(atom) || allowedNumericIdentifiers.contains(atom) {
            return true
        }
        if atom.hasSuffix(".count") {
            let base = String(atom.dropLast(".count".count))
            return isSimpleMemberChain(base) || matchesRegex(base, pattern: #"^[A-Za-z_]\w*(?:\??\.[A-Za-z_]\w*(?:\(\))?)+$"#)
        }
        if matchesRegex(atom, pattern: #"^(?:[A-Za-z_]\w*\??\.)*[a-z]\w*Count$"#) {
            return true
        }
        if matchesRegex(atom, pattern: #"^[a-z]\w*Ms$"#) {
            return true
        }
        if matchesRegex(atom, pattern: #"^(?:create|info|exit|http)Status$"#) {
            return true
        }
        if atom.hasPrefix("Int(") || atom.hasPrefix("Double(") {
            let bytes = Array(atom.utf8)
            if let open = bytes.firstIndex(of: 0x28), matchBalancedParenthesis(in: bytes, openAt: open) == bytes.count - 1 {
                return true
            }
        }
        return false
    }
}

// MARK: - Low-level lexing helpers

private extension PublicLogPrivacyScanner {
    enum LiteralExtraction {
        case unbalanced
        case parsed(endOffset: Int, interpolations: [Range<Int>])
    }

    static func splitSourceLines(_ source: String) -> [String] {
        source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func trimmedSourceLine(at line: Int, in lines: [String]) -> String {
        guard line >= 1, line <= lines.count else { return "" }
        return lines[line - 1].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func computeLineStarts(_ bytes: [UInt8]) -> [Int] {
        var starts = [0]
        for idx in bytes.indices where bytes[idx] == 0x0A {
            starts.append(idx + 1)
        }
        return starts
    }

    static func lineNumber(forByteOffset offset: Int, lineStarts: [Int]) -> Int {
        var lo = 0
        var hi = lineStarts.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lineStarts[mid] <= offset {
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return max(1, hi + 1)
    }

    static func blankBlockComment(_ bytes: inout [UInt8], start: Int) -> Int {
        var i = start
        var depth = 0
        while i < bytes.count {
            if bytes[i] == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x2A {
                depth += 1
                bytes[i] = 0x20
                bytes[i + 1] = 0x20
                i += 2
            } else if bytes[i] == 0x2A, i + 1 < bytes.count, bytes[i + 1] == 0x2F {
                depth -= 1
                bytes[i] = 0x20
                bytes[i + 1] = 0x20
                i += 2
                if depth == 0 { return i }
            } else {
                if bytes[i] != 0x0A { bytes[i] = 0x20 }
                i += 1
            }
        }
        return i
    }

    static func matchStringOpen(_ bytes: [UInt8], at start: Int) -> (StringContext, Int)? {
        var hashes = 0
        var i = start
        while i < bytes.count, bytes[i] == 0x23 { // #
            hashes += 1
            i += 1
        }
        guard i < bytes.count, bytes[i] == 0x22 else { return nil } // "
        if i + 2 < bytes.count, bytes[i + 1] == 0x22, bytes[i + 2] == 0x22 {
            // Distinguish `"""` multiline opening from empty string `""` followed by another quote only when newline or multiline syntax follows; in Swift `"""` always opens a multiline literal.
            return (StringContext(hashes: hashes, isMultiline: true), i + 3)
        }
        return (StringContext(hashes: hashes, isMultiline: false), i + 1)
    }

    static func matchStringClose(_ bytes: [UInt8], at start: Int, hashes: Int, isMultiline: Bool) -> Int? {
        let quoteCount = isMultiline ? 3 : 1
        guard start + quoteCount + hashes <= bytes.count else { return nil }
        for k in 0 ..< quoteCount where bytes[start + k] != 0x22 { return nil }
        for k in 0 ..< hashes where bytes[start + quoteCount + k] != 0x23 { return nil }
        return start + quoteCount + hashes
    }

    static func advanceInsideString(_ bytes: [UInt8], at i: Int, context: inout StringContext) -> Int? {
        guard bytes[i] == 0x5C else { return nil } // \
        let afterHashes = i + 1 + context.hashes
        guard afterHashes < bytes.count else { return bytes.count }
        for k in 0 ..< context.hashes where bytes[i + 1 + k] != 0x23 {
            return i + 1
        }
        if bytes[afterHashes] == 0x28 { // (
            context.inInterpolation = true
            context.interpolationParenDepth = 1
            return afterHashes + 1
        }
        return min(bytes.count, afterHashes + 1)
    }

    static func matchBalancedParenthesis(in bytes: [UInt8], openAt start: Int) -> Int? {
        guard start < bytes.count, bytes[start] == 0x28 else { return nil }
        var depth = 1
        var i = start + 1
        var stack: [StringContext] = []

        while i < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let next = advanceInsideString(bytes, at: i, context: &top) {
                    stack[stack.count - 1] = top
                    i = next
                    continue
                }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) {
                    stack.removeLast()
                    i = closeEnd
                    continue
                }
                i += 1
                continue
            }

            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) {
                stack.append(ctx)
                i = endOffset
                continue
            }
            if var top = stack.last, top.inInterpolation {
                if bytes[i] == 0x28 {
                    top.interpolationParenDepth += 1
                    stack[stack.count - 1] = top
                } else if bytes[i] == 0x29 {
                    top.interpolationParenDepth -= 1
                    if top.interpolationParenDepth == 0 {
                        top.inInterpolation = false
                    }
                    stack[stack.count - 1] = top
                }
                i += 1
                continue
            }
            if bytes[i] == 0x28 {
                depth += 1
            } else if bytes[i] == 0x29 {
                depth -= 1
                if depth == 0 {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    static func extractLiteralInterpolations(
        in bytes: [UInt8],
        bodyStart: Int,
        hashes: Int,
        isMultiline: Bool
    ) -> LiteralExtraction {
        var i = bodyStart
        var items: [Range<Int>] = []
        while i < bytes.count {
            if bytes[i] == 0x5C { // \
                let afterHashes = i + 1 + hashes
                var hashesMatch = afterHashes < bytes.count
                if hashesMatch {
                    for k in 0 ..< hashes where bytes[i + 1 + k] != 0x23 {
                        hashesMatch = false
                        break
                    }
                }
                if hashesMatch, bytes[afterHashes] == 0x28 {
                    guard let closeParen = matchBalancedParenthesis(in: bytes, openAt: afterHashes) else {
                        return .unbalanced
                    }
                    items.append((afterHashes + 1) ..< closeParen)
                    i = closeParen + 1
                    continue
                }
                i = hashesMatch ? min(bytes.count, afterHashes + 1) : i + 1
                continue
            }
            if let closeEnd = matchStringClose(bytes, at: i, hashes: hashes, isMultiline: isMultiline) {
                return .parsed(endOffset: closeEnd, interpolations: items)
            }
            i += 1
        }
        return .unbalanced
    }

    static func firstTopLevelArgumentRange(in bytes: [UInt8]) -> Range<Int> {
        var i = 0
        var paren = 0
        var bracket = 0
        var brace = 0
        var stack: [StringContext] = []

        while i < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let next = advanceInsideString(bytes, at: i, context: &top) {
                    stack[stack.count - 1] = top
                    i = next
                    continue
                }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) {
                    stack.removeLast()
                    i = closeEnd
                    continue
                }
                i += 1
                continue
            }
            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) {
                stack.append(ctx)
                i = endOffset
                continue
            }
            if var top = stack.last, top.inInterpolation {
                if bytes[i] == 0x28 {
                    top.interpolationParenDepth += 1
                    stack[stack.count - 1] = top
                } else if bytes[i] == 0x29 {
                    top.interpolationParenDepth -= 1
                    if top.interpolationParenDepth == 0 { top.inInterpolation = false }
                    stack[stack.count - 1] = top
                }
                i += 1
                continue
            }
            switch bytes[i] {
            case 0x28: paren += 1
            case 0x29: paren -= 1
            case 0x5B: bracket += 1
            case 0x5D: bracket -= 1
            case 0x7B: brace += 1
            case 0x7D: brace -= 1
            case 0x2C where paren == 0 && bracket == 0 && brace == 0:
                return 0 ..< i
            default: break
            }
            i += 1
        }
        return 0 ..< bytes.count
    }

    static func trimWhitespaceRange(_ bytes: [UInt8], range: Range<Int>) -> Range<Int> {
        var lo = range.lowerBound
        var hi = range.upperBound
        while lo < hi, isASCIIWhitespace(bytes[lo]) { lo += 1 }
        while hi > lo, isASCIIWhitespace(bytes[hi - 1]) { hi -= 1 }
        return lo ..< hi
    }

    static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    static func splitTopLevelCommas(_ text: String) -> [String] {
        let bytes = Array(text.utf8)
        var parts: [String] = []
        var start = 0
        var i = 0
        var paren = 0
        var bracket = 0
        var brace = 0
        var stack: [StringContext] = []

        while i < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let next = advanceInsideString(bytes, at: i, context: &top) {
                    stack[stack.count - 1] = top
                    i = next
                    continue
                }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) {
                    stack.removeLast()
                    i = closeEnd
                    continue
                }
                i += 1
                continue
            }
            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) {
                stack.append(ctx)
                i = endOffset
                continue
            }
            if var top = stack.last, top.inInterpolation {
                if bytes[i] == 0x28 { top.interpolationParenDepth += 1; stack[stack.count - 1] = top }
                else if bytes[i] == 0x29 {
                    top.interpolationParenDepth -= 1
                    if top.interpolationParenDepth == 0 { top.inInterpolation = false }
                    stack[stack.count - 1] = top
                }
                i += 1
                continue
            }
            switch bytes[i] {
            case 0x28: paren += 1
            case 0x29: paren -= 1
            case 0x5B: bracket += 1
            case 0x5D: bracket -= 1
            case 0x7B: brace += 1
            case 0x7D: brace -= 1
            case 0x2C where paren == 0 && bracket == 0 && brace == 0:
                parts.append(String(decoding: bytes[start ..< i], as: UTF8.self))
                start = i + 1
            default: break
            }
            i += 1
        }
        parts.append(String(decoding: bytes[start ..< bytes.count], as: UTF8.self))
        return parts
    }

    static func isPrivacyArgument(_ arg: String, level: String) -> Bool {
        matchesRegex(arg, pattern: #"^privacy\s*:\s*\.\#(level)\b"#)
    }

    static func stripBalancedOuterParens(_ text: String) -> String {
        var current = text
        while current.hasPrefix("("), current.hasSuffix(")") {
            let bytes = Array(current.utf8)
            if matchBalancedParenthesis(in: bytes, openAt: 0) == bytes.count - 1 {
                current = String(current.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        return current
    }

    static func isWholeCall(_ expr: String, allowedNames: Set<String>) -> Bool {
        let bytes = Array(expr.utf8)
        guard let openIndex = bytes.firstIndex(of: 0x28),
              matchBalancedParenthesis(in: bytes, openAt: openIndex) == bytes.count - 1
        else { return false }
        let prefix = String(decoding: bytes[0 ..< openIndex], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard matchesRegex(prefix, pattern: #"^(?:[A-Za-z_]\w*\.)*[A-Za-z_]\w*$"#) else { return false }
        let leaf = prefix.split(separator: ".").last.map(String.init) ?? prefix
        return allowedNames.contains(leaf)
    }

    static func isPlainStringLiteral(_ expr: String) -> Bool {
        let bytes = Array(expr.utf8)
        guard let (ctx, openEnd) = matchStringOpen(bytes, at: 0) else { return false }
        switch extractLiteralInterpolations(in: bytes, bodyStart: openEnd, hashes: ctx.hashes, isMultiline: ctx.isMultiline) {
        case let .parsed(endOffset, items):
            return endOffset == bytes.count && items.isEmpty
        case .unbalanced:
            return false
        }
    }

    static func splitTopLevelTernary(_ expr: String) -> (String, String, String)? {
        let bytes = Array(expr.utf8)
        var i = 0
        var paren = 0
        var bracket = 0
        var stack: [StringContext] = []
        var questionIndex: Int?
        var ternaryDepth = 0

        while i < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let next = advanceInsideString(bytes, at: i, context: &top) {
                    stack[stack.count - 1] = top
                    i = next
                    continue
                }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) {
                    stack.removeLast()
                    i = closeEnd
                    continue
                }
                i += 1
                continue
            }
            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) {
                stack.append(ctx)
                i = endOffset
                continue
            }
            if var top = stack.last, top.inInterpolation {
                if bytes[i] == 0x28 { top.interpolationParenDepth += 1; stack[stack.count - 1] = top }
                else if bytes[i] == 0x29 {
                    top.interpolationParenDepth -= 1
                    if top.interpolationParenDepth == 0 { top.inInterpolation = false }
                    stack[stack.count - 1] = top
                }
                i += 1
                continue
            }
            if bytes[i] == 0x28 { paren += 1; i += 1; continue }
            if bytes[i] == 0x29 { paren -= 1; i += 1; continue }
            if bytes[i] == 0x5B { bracket += 1; i += 1; continue }
            if bytes[i] == 0x5D { bracket -= 1; i += 1; continue }
            if paren == 0, bracket == 0 {
                // Ternary `?` in Swift must be surrounded by spaces (` ? `), distinguishing it from `?.` and `??`.
                if bytes[i] == 0x3F,
                   i > 0, isASCIIWhitespace(bytes[i - 1]),
                   i + 1 < bytes.count, isASCIIWhitespace(bytes[i + 1]) {
                    if questionIndex == nil {
                        questionIndex = i
                    } else {
                        ternaryDepth += 1
                    }
                } else if bytes[i] == 0x3A, let q = questionIndex {
                    if ternaryDepth == 0 {
                        let cond = String(decoding: bytes[0 ..< q], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        let tBranch = String(decoding: bytes[(q + 1) ..< i], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        let fBranch = String(decoding: bytes[(i + 1) ..< bytes.count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        return (cond, tBranch, fBranch)
                    }
                    ternaryDepth -= 1
                }
            }
            i += 1
        }
        return nil
    }

    static func splitTopLevelNilCoalescing(_ expr: String) -> (String, String)? {
        let bytes = Array(expr.utf8)
        var i = 0
        var paren = 0
        var stack: [StringContext] = []
        while i + 1 < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let next = advanceInsideString(bytes, at: i, context: &top) { stack[stack.count - 1] = top; i = next; continue }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) { stack.removeLast(); i = closeEnd; continue }
                i += 1; continue
            }
            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) { stack.append(ctx); i = endOffset; continue }
            if bytes[i] == 0x28 { paren += 1 }
            else if bytes[i] == 0x29 { paren -= 1 }
            else if paren == 0, bytes[i] == 0x3F, bytes[i + 1] == 0x3F {
                let lhs = String(decoding: bytes[0 ..< i], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let rhs = String(decoding: bytes[(i + 2) ..< bytes.count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return (lhs, rhs)
            }
            i += 1
        }
        return nil
    }

    static func splitTopLevelEquality(_ expr: String) -> (String, String)? {
        let bytes = Array(expr.utf8)
        var i = 0
        var paren = 0
        var stack: [StringContext] = []
        var found: (String, String)?
        while i + 1 < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let next = advanceInsideString(bytes, at: i, context: &top) { stack[stack.count - 1] = top; i = next; continue }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) { stack.removeLast(); i = closeEnd; continue }
                i += 1; continue
            }
            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) { stack.append(ctx); i = endOffset; continue }
            if bytes[i] == 0x28 { paren += 1 }
            else if bytes[i] == 0x29 { paren -= 1 }
            else if paren == 0,
                    (bytes[i] == 0x3D && bytes[i + 1] == 0x3D) || (bytes[i] == 0x21 && bytes[i + 1] == 0x3D) {
                guard found == nil else { return nil }
                let lhs = String(decoding: bytes[0 ..< i], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let rhs = String(decoding: bytes[(i + 2) ..< bytes.count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                found = (lhs, rhs)
                i += 2
                continue
            }
            i += 1
        }
        return found
    }

    static func splitTopLevelAdditive(_ expr: String) -> [String] {
        let bytes = Array(expr.utf8)
        var terms: [String] = []
        var start = 0
        var i = 0
        var paren = 0
        var stack: [StringContext] = []
        while i < bytes.count {
            if var top = stack.last, !top.inInterpolation {
                if let next = advanceInsideString(bytes, at: i, context: &top) { stack[stack.count - 1] = top; i = next; continue }
                if let closeEnd = matchStringClose(bytes, at: i, hashes: top.hashes, isMultiline: top.isMultiline) { stack.removeLast(); i = closeEnd; continue }
                i += 1; continue
            }
            if let (ctx, endOffset) = matchStringOpen(bytes, at: i) { stack.append(ctx); i = endOffset; continue }
            if bytes[i] == 0x28 { paren += 1 }
            else if bytes[i] == 0x29 { paren -= 1 }
            else if paren == 0,
                    (bytes[i] == 0x2B || bytes[i] == 0x2D),
                    i > 0, isASCIIWhitespace(bytes[i - 1]),
                    i + 1 < bytes.count, isASCIIWhitespace(bytes[i + 1]) {
                terms.append(String(decoding: bytes[start ..< i], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                start = i + 1
            }
            i += 1
        }
        terms.append(String(decoding: bytes[start ..< bytes.count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        return terms
    }

    static func isSimpleComparisonOperand(_ operand: String) -> Bool {
        operand == "nil"
            || isNumericLiteral(operand)
            || isPlainStringLiteral(operand)
            || isSimpleMemberChain(operand)
            || matchesRegex(operand, pattern: #"^\.[A-Za-z_]\w*$"#)
    }

    static func isSimpleMemberChain(_ expr: String) -> Bool {
        matchesRegex(expr, pattern: #"^[A-Za-z_]\w*(?:\??\.[A-Za-z_0-9]+)*$"#)
    }

    static func isNumericLiteral(_ expr: String) -> Bool {
        matchesRegex(expr, pattern: #"^-?[0-9][0-9_]*(?:\.[0-9_]+)?$"#)
    }

    static func matchesRegex(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    static func truncated(_ text: String, limit: Int = 80) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
        return singleLine.count <= limit ? singleLine : String(singleLine.prefix(limit)) + "..."
    }
}
