//
//  NowPlayingReportTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("The Now playing report the host writes for the Widgets module")
struct NowPlayingReportTests {
    private let host = NowPlayingReport.Host(processIdentifier: 4242, startTime: 1_700_000_000_000_000)
    private let all = Set(NowPlayingReport.Field.allCases)

    private func track(title: String = "Song", artist: String? = "Band", isPlaying: Bool = true, fields: Set<NowPlayingReport.Field>? = nil) -> NowPlayingReport {
        NowPlayingReport.track(title: title, artist: artist, isPlaying: isPlaying, fields: fields ?? all, host: host)
    }

    /// A folder of its own that is removed afterwards.
    private func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NowPlayingReportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    /// Leading jamo (L) and a vowel (V): a cut of `L×12 V` to `L×12` lets the next L join it.
    private static let jamoInputs: [String] = {
        let lead = "\u{1100}"
        let vowel = "\u{1161}"
        let twelve = String(repeating: lead, count: 12)
        let one = twelve + vowel + lead
        let two = String(repeating: lead, count: 20) + vowel + String(repeating: lead, count: 3)
        let three = String(repeating: twelve + vowel, count: 30)
        return [one, two, three]
    }()

    // MARK: Text

    @Test("Control, format and bidirectional characters, line separators and private-use code points are removed")
    func removesInvisibles() {
        #expect(NowPlayingReport.clean("Ex\u{202E}ample\u{200B}Song\u{2028}Two\u{2029}\u{0007}!") == "ExampleSongTwo!")
        #expect(NowPlayingReport.clean("a\u{2066}b\u{2069}c\u{E000}d\u{FFFF}e\u{034F}f") == "abcdef")
    }

    @Test("Joiners and variation selectors inside a character with a visible base are kept, so emoji and scripts read as written")
    func keepsJoinersWithABase() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let cleanedFamily = NowPlayingReport.clean(family)
        #expect(cleanedFamily == family)
        #expect(cleanedFamily.count == 1 && cleanedFamily.unicodeScalars.count == 5)
        #expect(NowPlayingReport.clean("\u{2764}\u{FE0F}") == "\u{2764}\u{FE0F}")
        #expect(NowPlayingReport.clean("\u{2764}\u{FE0E}").unicodeScalars.last?.value == 0xFE0E)
        #expect(NowPlayingReport.clean("\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}") == "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}")
        #expect(NowPlayingReport.clean("\u{0915}\u{094D}\u{200D}\u{0937}") == "\u{0915}\u{094D}\u{200D}\u{0937}")
        #expect(NowPlayingReport.clean("\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}").unicodeScalars.count == 4)
        // Later variation selectors and tag characters stay dropped, even beside a base.
        #expect(NowPlayingReport.clean("a\u{E0100}b\u{E0020}c") == "abc")
    }

    @Test("A joiner with no base is dropped: at the start, after a space, and alone")
    func dropsALoneJoiner() {
        #expect(NowPlayingReport.clean("\u{200D}") == "")
        #expect(NowPlayingReport.clean("\u{200D}ab") == "ab")
        #expect(NowPlayingReport.clean(" \u{200D}") == "")
        #expect(NowPlayingReport.clean("a \u{200D}b") == "a b", "a space and a joiner is still a space")
        #expect(NowPlayingReport.clean("\u{200C}\u{FE0F}") == "")
        #expect(NowPlayingReport.clean("a\u{200B}\u{200D}b") == "ab")
    }

    @Test("Bidirectional controls, the zero-width space, the soft hyphen and the word joiner are still dropped")
    func stillDropsTheRest() {
        #expect(NowPlayingReport.clean("a\u{202E}b\u{2066}c\u{200B}d\u{00AD}e\u{2060}f") == "abcdef")
        // A control between splits the character, so the joiner that follows it has no base and goes too.
        #expect(NowPlayingReport.clean("\u{1F468}\u{202E}\u{200D}\u{1F469}") == "\u{1F468}\u{1F469}")
    }

    @Test("Quotes are kept: a title may have them")
    func keepsQuotes() {
        #expect(NowPlayingReport.clean("\"Heroes\" (Live) – “Take” ‘Five’ 「x」") == "\"Heroes\" (Live) – “Take” ‘Five’ 「x」")
    }

    @Test("Every kind of space, a tab and a line break become one space, and the ends are trimmed")
    func collapsesSpace() {
        #expect(NowPlayingReport.clean("  a \t  b\u{00A0}\u{3000}c\r\nd  ") == "a b c d")
    }

    @Test("A field that is empty once cleaned stays empty, with no placeholder")
    func emptyStaysEmpty() {
        #expect(NowPlayingReport.clean("\u{200B}\u{202E}   ") == "")
        #expect(NowPlayingReport.clean("") == "")
        #expect(NowPlayingReport.clean("\u{0301}\u{0302}") == "", "a mark with nothing to attach to")
        #expect(track(title: "\u{200B}", artist: "\u{200B}").title == "")
        #expect(track(title: "\u{200B}", artist: "\u{200B}").artist == "")
        #expect(track(artist: nil).artist == "")
    }

    @Test("A field is cut to 200 characters, counted as it reads, and to 800 scalars")
    func capsLength() {
        let long = String(repeating: "a", count: NowPlayingReport.maximumScalars * 3)
        #expect(NowPlayingReport.clean(long).count == NowPlayingReport.maximumCharacters)
        let family = "👨‍👩‍👧"
        #expect(NowPlayingReport.clean(String(repeating: family, count: 500)).count <= NowPlayingReport.maximumCharacters)
        // Four scalars to a character (a letter and three marks): 200 characters would be 800 scalars, the most there is.
        let heavy = String(repeating: "e\u{0301}\u{0302}\u{0303}", count: 500)
        let cleaned = NowPlayingReport.clean(heavy)
        #expect(cleaned.count <= NowPlayingReport.maximumCharacters)
        #expect(cleaned.unicodeScalars.count <= NowPlayingReport.maximumScalars)
    }

    @Test("A joiner chain is cut to 12 scalars without ending on a joiner that would join the next character")
    func joinerChainCut() {
        let chain = "\u{1F468}" + String(repeating: "\u{200D}\u{1F469}", count: 20) + "\u{1F467}"
        let cleaned = NowPlayingReport.clean(chain)
        #expect(cleaned.unicodeScalars.count <= NowPlayingReport.maximumScalarsPerCharacter)
        #expect(cleaned.unicodeScalars.last?.value != 0x200D)
        #expect(NowPlayingReport.clean(cleaned) == cleaned)
    }

    @Test("A cut that changes where characters break settles: conjoining jamo, cut and joined to the next, are stable and within the cap", arguments: NowPlayingReportTests.jamoInputs)
    func jamoCutSettles(raw: String) {
        let cleaned = NowPlayingReport.clean(raw)
        #expect(NowPlayingReport.clean(cleaned) == cleaned)
        for character in cleaned {
            #expect(character.unicodeScalars.count <= NowPlayingReport.maximumScalarsPerCharacter)
        }
    }

    @Test("One visible character can't carry hundreds of scalars")
    func capsScalarsPerCharacter() {
        let marks = String(repeating: "\u{0301}", count: 300)
        let cleaned = NowPlayingReport.clean("e" + marks)
        #expect(cleaned.unicodeScalars.count <= NowPlayingReport.maximumScalarsPerCharacter)
        #expect(cleaned.unicodeScalars.first == "e", "the letter stays; hasPrefix would compare whole characters")
        // A chain of Indic conjuncts is one character of any length; it stays text and stays short.
        let chain = String(repeating: "\u{0915}\u{094D}\u{200B}", count: 50) + "\u{0915}"
        #expect(NowPlayingReport.clean(chain).unicodeScalars.count <= NowPlayingReport.maximumScalarsPerCharacter)
    }

    @Test("Whatever the input, cleaning never traps and gives the same answer again", arguments: [
        "", " ", "\u{0}", "\u{D7FF}\u{E000}", "a\u{200D}b", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", " \u{200D}\u{1F468}", "\u{2764}\u{FE0F}\u{FE0F}",
        "a" + String(repeating: "\u{200D}\u{1F469}", count: 40) + "\u{1F469}", "\u{1F468}" + String(repeating: "\u{200D}", count: 11) + "\u{1F469}",
        NowPlayingReportTests.jamoInputs[0], "\u{1F1E6}\u{1F1E7}\u{1F1E8}", "🏳️‍🌈", "\u{1100}\u{1161}\u{11A8}", "e\u{0301}",
        String(repeating: "\u{0915}\u{094D}", count: 600), String(repeating: "\u{200D}", count: 2000), String(repeating: "x ", count: 900),
    ])
    func totalAndStable(raw: String) {
        let cleaned = NowPlayingReport.clean(raw)
        #expect(cleaned.count <= NowPlayingReport.maximumCharacters)
        #expect(cleaned.unicodeScalars.count <= NowPlayingReport.maximumScalars)
        #expect(NowPlayingReport.clean(cleaned) == cleaned)
    }

    // MARK: The fields and the format

    @Test("Only the fields that were asked for are written")
    func onlyAskedFields() {
        let titleOnly = track(fields: [.title])
        #expect(titleOnly.title == "Song")
        #expect(titleOnly.artist == nil)
        #expect(titleOnly.isPlaying == nil)
        let none = track(fields: [.playing, .artist])
        #expect(none.title == nil)
        #expect(none.artist == "Band")
        #expect(none.isPlaying == true)
    }

    @Test("A fields parameter names fields from the list, or the request is refused")
    func fieldsParameter() {
        #expect(NowPlayingReport.fields(inParameter: "title,artist,playing") == all)
        #expect(NowPlayingReport.fields(inParameter: "title") == [.title])
        #expect(NowPlayingReport.fields(inParameter: "playing,title,title") == [.playing, .title])
        for refused in [nil, "", ",", "title,", "album", "title,album", "Title", "title artist", "artwork", "position", String(repeating: "title,", count: 20)] {
            #expect(NowPlayingReport.fields(inParameter: refused) == nil, "\(String(describing: refused))")
        }
    }

    @Test("A report round-trips through its bytes and holds the state, the host and the asked-for fields only")
    func roundTrips() throws {
        let original = track(title: "Take Five", artist: "Dave Brubeck", isPlaying: false)
        let decoded = try #require(NowPlayingReport.decode(original.encoded(), host: host))
        #expect(decoded == original)
        let root = try #require(try PropertyListSerialization.propertyList(from: original.encoded(), format: nil) as? [String: Any])
        #expect(Set(root.keys) == ["version", "state", "title", "artist", "isPlaying", "host"])
        #expect(root["state"] as? String == "track")
        let hostFields = try #require(root["host"] as? [String: Any])
        #expect(Set(hostFields.keys) == ["processIdentifier", "startTime"])
    }

    @Test("Off and idle hold no track, and a file in either state that carries one is refused")
    func offAndIdle() throws {
        for report in [NowPlayingReport.off(reason: .suiteOff, host: host), NowPlayingReport.idle(host: host)] {
            let decoded = try #require(NowPlayingReport.decode(report.encoded(), host: host))
            #expect(decoded == report)
            #expect(decoded.title == nil && decoded.artist == nil && decoded.isPlaying == nil)
        }
        var forged = NowPlayingReport.off(reason: .moduleOff, host: host)
        forged.title = "Still here"
        #expect(try NowPlayingReport.decode(forged.encoded(), host: host) == nil)
    }

    @Test("Off says why, and only off does")
    func offReason() throws {
        for reason in [NowPlayingReport.Reason.moduleOff, .suiteOff, .keptOffAfterCrash] {
            let decoded = try #require(NowPlayingReport.decode(NowPlayingReport.off(reason: reason, host: host).encoded(), host: host))
            #expect(decoded.state == .off && decoded.reason == reason)
        }
        var withoutReason = NowPlayingReport.off(reason: .moduleOff, host: host)
        withoutReason.reason = nil
        #expect(try NowPlayingReport.decode(withoutReason.encoded(), host: host) == nil, "off with no reason")
        var idleWithReason = NowPlayingReport.idle(host: host)
        idleWithReason.reason = .moduleOff
        #expect(try NowPlayingReport.decode(idleWithReason.encoded(), host: host) == nil, "idle with a reason")
        var trackWithReason = track()
        trackWithReason.reason = .suiteOff
        #expect(try NowPlayingReport.decode(trackWithReason.encoded(), host: host) == nil, "a track with a reason")
    }

    @Test("A report of another version, or one that names another host, is missing")
    func versionAndHost() throws {
        var other = track()
        other.version = NowPlayingReport.currentVersion + 1
        #expect(try NowPlayingReport.decode(other.encoded(), host: host) == nil)
        #expect(try NowPlayingReport.decode(track().encoded(), host: .init(processIdentifier: host.processIdentifier + 1, startTime: host.startTime)) == nil, "a file an earlier run left")
        #expect(try NowPlayingReport.decode(track().encoded(), host: .init(processIdentifier: host.processIdentifier, startTime: host.startTime + 1)) == nil, "the same process ID, another start time")
    }

    @Test("Bytes that aren't a report, or are too many, are missing")
    func notAReport() throws {
        #expect(NowPlayingReport.decode(Data("not a plist".utf8), host: host) == nil)
        #expect(NowPlayingReport.decode(Data(), host: host) == nil)
        var big = track()
        big.title = String(repeating: "x", count: NowPlayingReport.maximumFileBytes)
        #expect(try NowPlayingReport.decode(big.encoded(), host: host) == nil)
    }

    @Test("What is read is cleaned again, whatever the writer did")
    func readerCleansAgain() throws {
        var dirty = track()
        dirty.title = "A\u{202E}B\u{0007}\nC" + String(repeating: "z", count: 1000)
        dirty.artist = "\u{200B}"
        let data = try PropertyListEncoder().encode(dirty)
        let decoded = try #require(NowPlayingReport.decode(data, host: host))
        #expect(decoded.title?.hasPrefix("AB C") == true)
        #expect(decoded.title.map { $0.count <= NowPlayingReport.maximumCharacters } == true)
        #expect(decoded.artist == "")
    }

    @Test("A field a later version adds is ignored")
    func unknownFields() throws {
        var root = try #require(try PropertyListSerialization.propertyList(from: track().encoded(), format: nil) as? [String: Any])
        root["artwork"] = Data(count: 100)
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        #expect(NowPlayingReport.decode(data, host: host) == track())
    }

    @Test("The largest file the cleaner can produce is under the size cap, with astral scalars and every field")
    func largestFileFits() throws {
        // 200 characters of four scalars each (a plane-1 letter and three marks) is 800 scalars, the most one field keeps.
        let heavy = String(repeating: "\u{1D400}\u{0301}\u{0302}\u{0303}", count: 400)
        let report = track(title: heavy, artist: heavy)
        #expect(report.title?.unicodeScalars.count == NowPlayingReport.maximumScalars)
        let bytes = try report.encoded()
        #expect(bytes.count < NowPlayingReport.maximumFileBytes, "\(bytes.count) bytes")
        #expect(NowPlayingReport.decode(bytes, host: host) == report)
    }

    // MARK: The file

    @Test("The host writes a file only its owner can use, and the module reads it back")
    func writeAndRead() throws {
        try withFolder { folder in
            let url = folder.appending(path: "Rebrab/\(NowPlayingReport.fileName)")
            try track(title: "One").write(to: url)
            func mode() throws -> Int { try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) }
            #expect(try mode() == 0o600)
            #expect(NowPlayingReport.read(at: url, host: host) == track(title: "One"))
            // A second write replaces it whole, with the same mode, and leaves no temporary file behind.
            try track(title: "Two").write(to: url)
            #expect(NowPlayingReport.read(at: url, host: host)?.title == "Two")
            #expect(try mode() == 0o600)
            // Deleted and written again: 600 again.
            try FileManager.default.removeItem(at: url)
            try track(title: "Three").write(to: url)
            #expect(try mode() == 0o600)
            let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            #expect(names == [NowPlayingReport.fileName])
            let folderMode = try #require(FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int)
            #expect(folderMode == 0o700, "a folder the writer made")
        }
    }

    @Test("A file that isn't a regular file of the user's own, or can be read or written by others, is not read")
    func refusesWhatIsNotTheHosts() throws {
        try withFolder { folder in
            let url = folder.appending(path: NowPlayingReport.fileName)
            try track().write(to: url)
            #expect(NowPlayingReport.read(at: url, host: host) != nil)

            // Another owner.
            #expect(NowPlayingReport.read(at: url, host: host, ownerUID: getuid() &+ 1) == nil)

            // Readable or writable by the group or anyone.
            for mode in [0o620, 0o602, 0o660, 0o666, 0o640, 0o604, 0o644] {
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
                #expect(NowPlayingReport.read(at: url, host: host) == nil, "mode \(String(mode, radix: 8))")
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

            // A symbolic link, even to a good file.
            let link = folder.appending(path: "link.plist")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            #expect(NowPlayingReport.read(at: link, host: host) == nil)

            // A folder, a missing file, and a file of another host or another start time.
            #expect(NowPlayingReport.read(at: folder, host: host) == nil)
            #expect(NowPlayingReport.read(at: folder.appending(path: "missing.plist"), host: host) == nil)
            #expect(NowPlayingReport.read(at: url, host: .init(processIdentifier: host.processIdentifier + 1, startTime: host.startTime)) == nil)
            #expect(NowPlayingReport.read(at: url, host: .init(processIdentifier: host.processIdentifier, startTime: host.startTime + 1)) == nil)
        }
    }

    @Test("The folder ends at 0700 even when it was made 0755 first, and no temporary file is left")
    func folderIsSetTo0700() throws {
        try withFolder { folder in
            let host = folder.appending(path: "Caches/com.example.host")
            try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try track().write(to: host.appending(path: NowPlayingReport.fileName))
            #expect(try #require(FileManager.default.attributesOfItem(atPath: host.path)[.posixPermissions] as? Int) == 0o700)
            #expect(try FileManager.default.contentsOfDirectory(atPath: host.path) == [NowPlayingReport.fileName])
        }
    }

    @Test("A report over the cap isn't written and the last file stays")
    func overCapIsSkipped() throws {
        try withFolder { folder in
            let url = folder.appending(path: NowPlayingReport.fileName)
            try track(title: "Last").write(to: url)
            var big = track()
            big.title = String(repeating: "x", count: NowPlayingReport.maximumFileBytes)
            #expect(throws: NowPlayingReport.WriteError.overCap) { try big.write(to: url) }
            #expect(NowPlayingReport.read(at: url, host: host)?.title == "Last")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [NowPlayingReport.fileName])
        }
    }

    @Test("The delete at launch removes the report whatever process it names, and the temporary files, and nothing else")
    func removeLeftovers() throws {
        try withFolder { folder in
            let url = folder.appending(path: NowPlayingReport.fileName)
            let other = NowPlayingReport.Host(processIdentifier: 1, startTime: 1)
            try NowPlayingReport.track(title: "Old", artist: nil, isPlaying: true, fields: all, host: other).write(to: url)
            for name in [".nowPlaying.plist.123.AAAA", ".nowPlaying.plist.456.BBBB"] {
                #expect(FileManager.default.createFile(atPath: folder.appending(path: name).path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o600]))
            }
            #expect(FileManager.default.createFile(atPath: folder.appending(path: "imageCache.plist").path, contents: Data("x".utf8)))
            let unrelatedFolder = folder.appending(path: ".nowPlaying.plist.dir")
            try FileManager.default.createDirectory(at: unrelatedFolder, withIntermediateDirectories: false)
            #expect(NowPlayingReport.removeLeftovers(in: folder) == 3)
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["imageCache.plist", ".nowPlaying.plist.dir"])
            #expect(NowPlayingReport.removeLeftovers(in: folder) == 0, "nothing left, and a missing folder is no error")
            #expect(NowPlayingReport.removeLeftovers(in: folder.appending(path: "missing")) == 0)
        }
    }

    @Test("The delete at launch makes the folder if it is gone and sets it to 0700, and a write after a purge makes it again")
    func launchDeleteAndWriteSecureTheFolder() throws {
        try withFolder { folder in
            let host = folder.appending(path: "Caches/com.example.host")
            try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            #expect(NowPlayingReport.removeLeftovers(in: host) == 0)
            #expect(try #require(FileManager.default.attributesOfItem(atPath: host.path)[.posixPermissions] as? Int) == 0o700)

            try FileManager.default.removeItem(at: host)
            #expect(NowPlayingReport.removeLeftovers(in: host) == 0)
            #expect(try #require(FileManager.default.attributesOfItem(atPath: host.path)[.posixPermissions] as? Int) == 0o700)

            // The folder purged while a module watches: the next write makes it and the file again.
            try FileManager.default.removeItem(at: host)
            let url = host.appending(path: NowPlayingReport.fileName)
            try track().write(to: url)
            #expect(try #require(FileManager.default.attributesOfItem(atPath: host.path)[.posixPermissions] as? Int) == 0o700)
            #expect(NowPlayingReport.read(at: url, host: self.host) != nil)
        }
    }

    @Test("The delete at launch leaves a link, and a file of another owner")
    func removeLeftoversLeavesLinksAndOthers() throws {
        try withFolder { folder in
            let target = folder.appending(path: "target.plist")
            #expect(FileManager.default.createFile(atPath: target.path, contents: Data("x".utf8)))
            try FileManager.default.createSymbolicLink(at: folder.appending(path: NowPlayingReport.fileName), withDestinationURL: target)
            #expect(NowPlayingReport.removeLeftovers(in: folder) == 0)
            #expect(FileManager.default.fileExists(atPath: target.path))
            try FileManager.default.removeItem(at: folder.appending(path: NowPlayingReport.fileName))
            try track().write(to: folder.appending(path: NowPlayingReport.fileName))
            #expect(NowPlayingReport.removeLeftovers(in: folder, ownerUID: getuid() &+ 1) == 0)
        }
    }

    @Test("The later deletes remove only a file that names this host, ID and start time")
    func removeOwn() throws {
        try withFolder { folder in
            let url = folder.appending(path: NowPlayingReport.fileName)
            try track().write(to: url)
            let laterHost = NowPlayingReport.Host(processIdentifier: host.processIdentifier, startTime: host.startTime + 1)
            #expect(!NowPlayingReport.removeOwn(at: url, host: laterHost), "a later host with the same process ID")
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(NowPlayingReport.removeOwn(at: url, host: host))
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(!NowPlayingReport.removeOwn(at: url, host: host), "already gone")

            // An `off` file of this host goes too: the module deletes whatever state its host left as it ends with it.
            try NowPlayingReport.off(reason: .suiteOff, host: host).write(to: url)
            #expect(NowPlayingReport.removeOwn(at: url, host: host))
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("A named pipe is refused without waiting for a writer")
    func refusesAPipe() throws {
        try withFolder { folder in
            let pipe = folder.appending(path: "pipe.plist")
            #expect(mkfifo(pipe.path, 0o600) == 0)
            #expect(NowPlayingReport.read(at: pipe, host: host) == nil)
        }
    }

    @Test("A file bigger than allowed is not read, and an empty one is not either")
    func refusesBigAndEmpty() throws {
        try withFolder { folder in
            let big = folder.appending(path: "big.plist")
            #expect(FileManager.default.createFile(atPath: big.path, contents: Data(count: NowPlayingReport.maximumFileBytes + 1), attributes: [.posixPermissions: 0o600]))
            #expect(NowPlayingReport.read(at: big, host: host) == nil)
            let empty = folder.appending(path: "empty.plist")
            #expect(FileManager.default.createFile(atPath: empty.path, contents: Data(), attributes: [.posixPermissions: 0o600]))
            #expect(NowPlayingReport.read(at: empty, host: host) == nil)
        }
    }

    @Test("The file sits in the host's own Caches folder under a fixed name")
    func location() {
        let caches = URL(fileURLWithPath: "/tmp/Caches")
        #expect(NowPlayingReport.fileURL(host: "com.example.host", caches: caches)?.path == "/tmp/Caches/com.example.host/nowPlaying.plist")
        #expect(NowPlayingReport.fileURL(host: "com.example.host", caches: nil) == nil)
    }
}
