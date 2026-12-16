//
//  FileContentsReader.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Reads the first line of a text file for the file contents source.
enum FileContentsReader {
    static let readLimit = 4096
    static let lineLimit = 200

    /// The file's first line, trimmed, or nothing when it can't be read. Only an ordinary file is
    /// read, never a device or a pipe, and never more than the first few KB. A link to an ordinary
    /// file is read as that file. The kind is checked on the open file, so it can't be swapped
    /// between the check and the read, and opening never waits on a pipe.
    static func firstLine(path: String) -> FlowValue {
        let expanded = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.contains("\0") else { return .none }
        let descriptor = open(expanded, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .none }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              let data = try? handle.read(upToCount: readLimit)
        else { return .none }
        return line(from: data)
    }

    /// The text of the bytes, dropping a character the read limit cut in half at the end.
    private static func utf8Prefix(_ data: Data) -> String {
        for cut in 0 ... 3 where data.count >= cut {
            if let text = String(bytes: data.dropLast(cut), encoding: .utf8) { return text }
        }
        return ""
    }

    static func line(from data: Data) -> FlowValue {
        let text = utf8Prefix(data)
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        return .text(String(trimmed.prefix(lineLimit)))
    }
}
