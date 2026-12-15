//
//  CoreImportsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

@Suite("NotchCore imports")
struct CoreImportsTests {
    /// The NotchCore sources, found from this file: Tests/NotchCoreTests/ up to the
    /// package root, then Sources/NotchCore.
    private static let sourcesDirectory = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Sources/NotchCore", directoryHint: .isDirectory)

    private static let uiFrameworks: Set<Substring> = ["SwiftUI", "AppKit", "Cocoa"]
    private static let importKinds: Set<Substring> = ["typealias", "struct", "class", "enum", "protocol", "let", "var", "func"]

    /// Whether a line imports a UI framework, with or without attributes such as
    /// `@_exported` or a kind such as `import struct SwiftUI.Color`.
    private static func importsUIFramework(_ line: Substring) -> Bool {
        var words = line.split(whereSeparator: \.isWhitespace).drop { $0.hasPrefix("@") }
        guard words.first == "import" else { return false }
        words = words.dropFirst()
        if let kind = words.first, importKinds.contains(kind) { words = words.dropFirst() }
        guard let module = words.first?.split(separator: ".").first else { return false }
        return uiFrameworks.contains(module)
    }

    @Test("No NotchCore source imports SwiftUI or AppKit, so the core stays testable without UI")
    func coreHasNoUIImports() throws {
        let files = try Self.swiftFiles()
        #expect(!files.isEmpty, "found no sources under \(Self.sourcesDirectory.path)")

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
                #expect(
                    !Self.importsUIFramework(line),
                    "\(file.lastPathComponent) imports a UI framework: \(line)"
                )
            }
        }
    }

    @Test("The import check catches the forms it claims to")
    func patternCatchesUIImports() {
        for line in ["import SwiftUI", "import AppKit", "  import Cocoa", "@_exported import SwiftUI", "@preconcurrency import AppKit", "import struct SwiftUI.Color"] {
            #expect(Self.importsUIFramework(line[...]), "\(line)")
        }
        for line in ["import Foundation", "import CoreGraphics", "import SwiftUIExtras", "// import SwiftUI is not allowed"] {
            #expect(!Self.importsUIFramework(line[...]), "\(line)")
        }
    }

    private static func swiftFiles() throws -> [URL] {
        let enumerator = try #require(FileManager.default.enumerator(at: sourcesDirectory, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}
