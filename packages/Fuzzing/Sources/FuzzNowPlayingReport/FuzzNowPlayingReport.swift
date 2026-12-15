//
//  FuzzNowPlayingReport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//
//  libFuzzer harness for NowPlayingReport: the cleaner that runs on what a player says is playing (any web page can set a
//  title), and the parser of a file any process of the user can write. A failed property counts as a finding, like a crash.
//
//  -sanitize=fuzzer works only on Linux, so fuzzing runs in CI; -DFUZZ_REPLAY replays the corpus on macOS.
//

import Foundation

private let host = NowPlayingReport.Host(processIdentifier: 4242, startTime: 1)

/// Called by libFuzzer for each generated input. It always returns 0; failures trap.
@_cdecl("LLVMFuzzerTestOneInput")
public func LLVMFuzzerTestOneInput(_ start: UnsafeRawPointer, _ count: Int) -> CInt {
    let data = Data(UnsafeRawBufferPointer(start: start, count: count))

    // The parser reads whatever a process of the user wrote: it never traps, and what it accepts is bounded.
    if let report = NowPlayingReport.decode(data, host: host) {
        checkBounds(report)
        precondition(report.host == host, "A report for another host was accepted")
        precondition(data.count <= NowPlayingReport.maximumFileBytes, "A file over the cap was accepted")
        if let bytes = try? report.encoded() {
            precondition(NowPlayingReport.decode(bytes, host: host) == report, "A report does not survive its own bytes")
        }
    }

    // The cleaner reads whatever a player says is playing.
    if let text = String(data: data, encoding: .utf8) {
        let cleaned = NowPlayingReport.clean(text)
        precondition(cleaned.count <= NowPlayingReport.maximumCharacters, "Too many characters kept")
        precondition(cleaned.unicodeScalars.count <= NowPlayingReport.maximumScalars, "Too many scalars kept")
        precondition(NowPlayingReport.clean(cleaned) == cleaned, "Cleaning is not stable")
        precondition(!cleaned.hasPrefix(" ") && !cleaned.hasSuffix(" "), "Space left at an end")
        precondition(cleaned.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }, "A control character survived")

        // And a track built from it stays within the same bounds, whichever fields are asked for.
        let report = NowPlayingReport.track(title: text, artist: text, isPlaying: true, fields: Set(NowPlayingReport.Field.allCases), host: host)
        checkBounds(report)
        if let bytes = try? report.encoded() {
            precondition(bytes.count <= NowPlayingReport.maximumFileBytes, "The largest cleaned file is over the cap: \(bytes.count) bytes")
        }

        // A fields parameter gives a subset of the three fields or nothing.
        if let fields = NowPlayingReport.fields(inParameter: text) {
            precondition(!fields.isEmpty && fields.isSubset(of: Set(NowPlayingReport.Field.allCases)), "Fields outside the list")
        }
    }
    return 0
}

private func checkBounds(_ report: NowPlayingReport) {
    for text in [report.title, report.artist].compactMap({ $0 }) {
        precondition(text.count <= NowPlayingReport.maximumCharacters, "A field over the character cap")
        precondition(text.unicodeScalars.count <= NowPlayingReport.maximumScalars, "A field over the scalar cap")
    }
    if report.state != .track {
        precondition(report.title == nil && report.artist == nil && report.isPlaying == nil, "A track outside the track state")
    }
}

#if FUZZ_REPLAY
    /// Replays every file in a corpus directory through the harness, for macOS where libFuzzer is unavailable.
    @main
    enum Replay {
        static func main() {
            let arguments = CommandLine.arguments
            guard arguments.count > 1 else {
                FileHandle.standardError.write(Data("usage: FuzzNowPlayingReport <corpus-dir>...\n".utf8))
                exit(2)
            }

            var replayed = 0
            for directory in arguments.dropFirst() {
                let url = URL(fileURLWithPath: directory)
                let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                for file in files {
                    guard let data = try? Data(contentsOf: file) else { continue }
                    data.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        _ = LLVMFuzzerTestOneInput(base, raw.count)
                    }
                    replayed += 1
                }
            }

            print("replayed \(replayed) corpus inputs; all properties held")
        }
    }
#endif
