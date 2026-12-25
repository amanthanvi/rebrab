//
//  NowPlayingReport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What is playing, as Rebrab hands it to the Widgets module for its "Now playing" step (WID-010).
///
/// The host writes it to a small file in its own Caches folder, and only while the module asks for it. The file holds its own
/// state and the host's process ID and start time, so nothing in defaults says whether it can be used. The module reads the
/// fields it asked for and nothing else of the notch's Now Playing: no album, artwork, player or position.
///
/// Any process of the same user can write such a file, so nothing here makes the report *trusted*. What this does is bound it:
/// text is cleaned and cut on both sides, a file that isn't the host's own regular file is not read, and what is read can only
/// be shown, since actions run from menu entries a person chooses. The checks are hygiene against same-user code, not a
/// boundary; the folder's mode keeps other users out.
///
/// This file is the format and its checks. The host writes the file (`NowPlayingFileWriter`) and the Widgets module reads
/// it (`NowPlayingFeed`).
public struct NowPlayingReport: Codable, Equatable, Sendable {
    /// The notch registry and the Widgets helper must agree on whether this source ships.
    public static let hasLanded = true
    #if DEBUG
        public static let isOffered = true
    #else
        public static let isOffered = hasLanded
    #endif

    /// The shape this build writes and reads. A change that older readers could misread raises it, and a reader treats a
    /// report with another version as missing instead of guessing at it.
    public static let currentVersion = 1
    /// The longest title or artist, in visible characters, after cleaning (`WidgetText.longLimit`).
    public static let maximumCharacters = 200
    /// The most scalars one title or artist keeps.
    public static let maximumScalars = 800
    /// The most scalars one visible character keeps, so a chain of combining marks stays a character.
    public static let maximumScalarsPerCharacter = 12
    /// The most of the file that is read. A bigger file is not the host's, and the cleaning limits keep a real one under it.
    public static let maximumFileBytes = 8 * 1024
    /// The file's name in the host's Caches folder.
    public static let fileName = "nowPlaying.plist"
    /// The requests a module sends to start, and to stop, the host's writing (like `watch-spaces`). The first names its
    /// fields: `rebrab://watch-now-playing?fields=title,artist,playing`.
    public static let watchRequest = "watch-now-playing"
    public static let unwatchRequest = "unwatch-now-playing"
    public static let fieldsParameter = "fields"

    /// Where Now Playing stands.
    public enum State: String, Codable, Sendable {
        /// Not running: the module is off, the notch suite is off or safe mode keeps it off.
        case off
        /// Running, with nothing playing.
        case idle
        /// A track plays, and the fields the watchers asked for are in the file.
        case track
    }

    /// Why Now Playing is not running, so the module can say which and where to turn it on.
    public enum Reason: String, Codable, Sendable {
        case moduleOff
        case suiteOff
        case keptOffAfterCrash
    }

    /// What a watcher can ask for. Never the album, the artwork, the app or the position.
    public enum Field: String, CaseIterable, Codable, Sendable {
        case title
        case artist
        case playing
    }

    /// A host process, as `HostTrust` keys one: its ID and when it started, so a reused process ID is another host.
    public struct Host: Codable, Equatable, Sendable {
        public var processIdentifier: Int32
        public var startTime: UInt64

        public init(processIdentifier: Int32, startTime: UInt64) {
            self.processIdentifier = processIdentifier
            self.startTime = startTime
        }
    }

    public var version: Int
    public var state: State
    /// Only with `off`.
    public var reason: Reason?
    /// Only in `track`, and only the fields that were asked for. Empty once cleaned stays empty.
    public var title: String?
    public var artist: String?
    public var isPlaying: Bool?
    public var host: Host

    private init(state: State, reason: Reason? = nil, title: String? = nil, artist: String? = nil, isPlaying: Bool? = nil, host: Host) {
        self.version = Self.currentVersion
        self.state = state
        self.reason = reason
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.host = host
    }

    /// Now Playing is not running, and why. No track is in the file.
    public static func off(reason: Reason, host: Host) -> NowPlayingReport {
        NowPlayingReport(state: .off, reason: reason, host: host)
    }

    /// Now Playing runs and nothing plays.
    public static func idle(host: Host) -> NowPlayingReport {
        NowPlayingReport(state: .idle, host: host)
    }

    /// A track, with the text cleaned and cut, and only the fields in `fields`.
    public static func track(title: String, artist: String?, isPlaying: Bool, fields: Set<Field>, host: Host) -> NowPlayingReport {
        NowPlayingReport(
            state: .track,
            title: fields.contains(.title) ? clean(title) : nil,
            artist: fields.contains(.artist) ? clean(artist ?? "") : nil,
            isPlaying: fields.contains(.playing) ? isPlaying : nil,
            host: host
        )
    }

    // MARK: The fields a watcher asks for

    /// The fields named in a `fields` parameter, such as `title,artist,playing`, or nil for a request that names none or
    /// names anything else: a request that asks for what can't be given is refused, not trimmed.
    public static func fields(inParameter value: String?) -> Set<Field>? {
        guard let value, !value.isEmpty, value.utf8.count <= 64 else { return nil }
        var result = Set<Field>()
        for name in value.split(separator: ",", omittingEmptySubsequences: false) {
            guard let field = Field(rawValue: String(name)) else { return nil }
            result.insert(field)
        }
        return result.isEmpty ? nil : result
    }

    // MARK: Text

    /// The text the way a person would read it on one line: control, format, default-ignorable, private-use and unassigned code
    /// points and the line and paragraph separators (U+2028, U+2029) removed, **except the joiners U+200C and U+200D and the
    /// variation selectors U+FE00 to U+FE0F inside a character that has a visible base**, so emoji sequences and scripts that
    /// need them read as written (a joiner on its own, or on a space, is dropped; bidirectional controls, the zero-width
    /// space, the soft hyphen, the word joiner, tag characters and the later variation selectors always are); every kind of
    /// space (and a tab or a line break) a single space, the ends trimmed, **quotes kept**, an empty text left empty, each
    /// visible character kept to `maximumScalarsPerCharacter` scalars, and at most `maximumCharacters` characters and
    /// `maximumScalars` scalars, repeated until a cut that changes where characters break has settled, so cleaning twice is
    /// cleaning once. Done by the host before it writes and by the module when it reads. It never traps.
    public static func clean(_ raw: String) -> String {
        // A cut can change where characters break (a Hangul syllable cut short joins the jamo after it), so the cleaning is
        // repeated until it stops changing the text. A pass only removes scalars, so it ends; the bound is the most it could take.
        var text = cutToLimits(visibleText(raw))
        for _ in 0..<maximumScalars {
            let next = cutToLimits(visibleText(text))
            if next == text { break }
            text = next
        }
        return text
    }

    /// The text with what can't be read removed and the spaces collapsed, before it is cut.
    private static func visibleText(_ raw: String) -> String {
        var output = ""
        var lastWasSpace = true
        // Only the start of a long text is looked at: what is cut off could never be shown.
        for character in raw.prefix(maximumScalars) {
            let scalars = Array(character.unicodeScalars)
            if scalars.allSatisfy(isSpaceLike) {
                if !lastWasSpace { output.append(" ") }
                lastWasSpace = true
                continue
            }
            // A joiner is not a base: a character of a space and a joiner has none.
            guard scalars.contains(where: { !isDropped($0) && !isSpaceLike($0) && !isMark($0) }) else {
                if scalars.contains(where: isSpaceLike) {
                    if !lastWasSpace { output.append(" ") }
                    lastWasSpace = true
                }
                continue
            }
            let kept = scalars.filter { (!isDropped($0) || isJoiner($0)) && !isSpaceLike($0) }
            output.unicodeScalars.append(contentsOf: kept)
            lastWasSpace = false
        }
        while output.hasSuffix(" ") { output.removeLast() }
        return output
    }

    private static func cutToLimits(_ output: String) -> String {
        // The length is of the text as it reads now: dropping a scalar can join its neighbours into one longer character.
        var result = ""
        var total = 0
        for character in output.prefix(maximumCharacters) {
            var scalars = Array(character.unicodeScalars.prefix(maximumScalarsPerCharacter))
            // A cut can end on a joiner, which would join the next character to this one and cut it again on a second pass.
            if scalars.count < character.unicodeScalars.count {
                while scalars.last?.value == 0x200D { scalars.removeLast() }
            }
            guard total + scalars.count <= maximumScalars else { break }
            result.unicodeScalars.append(contentsOf: scalars)
            total += scalars.count
        }
        // The cut can land after a space.
        var cut = String(result.prefix(maximumCharacters))
        while cut.hasSuffix(" ") { cut.removeLast() }
        return cut
    }

    private static func isSpaceLike(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 9 || scalar.value == 10 || scalar.value == 13 || scalar.properties.generalCategory == .spaceSeparator
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    /// Zero-width non-joiner, zero-width joiner and the variation selectors 1 to 16: default-ignorable, yet text needs them.
    private static func isJoiner(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x200C || scalar.value == 0x200D || (0xFE00...0xFE0F).contains(scalar.value)
    }

    private static func isDropped(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isDefaultIgnorableCodePoint { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return true
        default: return false
        }
    }

    // MARK: The file

    /// Where the host keeps the file: its bundle's folder in Caches.
    public static func fileURL(host: String, caches: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) -> URL? {
        caches?.appending(path: host, directoryHint: .isDirectory).appending(path: fileName, directoryHint: .notDirectory)
    }

    /// The bytes to write.
    public func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }

    /// The report in the bytes, or nil when they are too many, aren't one, are of another version, name another host (its ID
    /// **and** start time), or hold track fields outside the `track` state. The text is cleaned again: what is read is not
    /// trusted to have been cleaned.
    public static func decode(_ data: Data, host: Host) -> NowPlayingReport? {
        guard data.count <= maximumFileBytes,
              let report = try? PropertyListDecoder().decode(Self.self, from: data),
              report.version == currentVersion,
              report.host == host
        else { return nil }
        // `off` says why, and only `off` does; only `track` carries a track.
        guard (report.state == .off) == (report.reason != nil) else { return nil }
        if report.state != .track {
            guard report.title == nil, report.artist == nil, report.isPlaying == nil else { return nil }
            return report
        }
        var cleaned = report
        cleaned.title = report.title.map(clean)
        cleaned.artist = report.artist.map(clean)
        return cleaned
    }

    /// What stops a write.
    public enum WriteError: Error, Equatable {
        /// The report's bytes would be over `maximumFileBytes`. Nothing is written and the last file stays.
        case overCap
        case couldNotCreate
        case couldNotReplace
    }

    /// Writes the report for the module to read: to a new file in the same folder named `.nowPlaying.plist.<pid>.<uuid>`,
    /// created exclusively without following a link with a mode only the owner can use, then moved over the old one, so a
    /// reader never sees half a file or one anyone else could read. The folder is made if it isn't there and is set to 0700
    /// whether or not it was (`createDirectory(attributes:)` leaves an existing folder as it is). A report over the cap is
    /// not written. Every write and delete is meant to run on the host's one serial queue.
    public func write(to url: URL, fileManager: FileManager = .default) throws {
        let bytes = try encoded()
        guard bytes.count <= Self.maximumFileBytes else { throw WriteError.overCap }
        let folder = url.deletingLastPathComponent()
        try Self.secureFolder(folder, fileManager: fileManager)
        let temporary = folder.appending(path: "\(Self.temporaryPrefix)\(getpid()).\(UUID().uuidString)", directoryHint: .notDirectory)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw WriteError.couldNotCreate }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else { throw WriteError.couldNotReplace }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    /// Makes the folder if it is gone and sets it to 0700, whether or not it was there (`createDirectory(attributes:)` leaves an
    /// existing folder as it is, and it is 0755 today). The host does it on every write, because the folder can be deleted
    /// while a module watches, and in the launch delete.
    public static func secureFolder(_ folder: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    /// The start of a temporary file's name.
    public static let temporaryPrefix = ".\(fileName)."

    /// The delete at launch, before any module starts: the report whatever process it names, and every temporary file, in the
    /// host's folder, which it also makes if it is gone and sets to 0700 (`secureFolder`, best effort). Only regular files of
    /// the user's own are removed, never a link or a folder. It is for the launch alone, which the caller runs only in
    /// `bootstrapTask` after the single-instance guard and never in a test host (`TestHosting.isActive`): a rule that only a
    /// file naming this host may be deleted would never fire here, since the file names the host before. Returns how many it
    /// removed.
    @discardableResult
    public static func removeLeftovers(in folder: URL, ownerUID: uid_t = getuid(), fileManager: FileManager = .default) -> Int {
        try? secureFolder(folder, fileManager: fileManager)
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        var removed = 0
        for name in names where name == fileName || name.hasPrefix(temporaryPrefix) {
            let path = folder.appending(path: name, directoryHint: .notDirectory).path
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == ownerUID else { continue }
            if unlink(path) == 0 { removed += 1 }
        }
        return removed
    }

    /// The delete on the last watcher and at a clean quit: the file only if it names this host (its ID and start time).
    /// Anything else, a later host's file included, is left. The module calls it as it ends with its host
    /// (`ModuleHostWatch.endWithHost`), so a host that was killed or crashed leaves no file once the module exits. Returns
    /// whether it removed one.
    @discardableResult
    public static func removeOwn(at url: URL, host: Host, ownerUID: uid_t = getuid()) -> Bool {
        guard read(at: url, host: host, ownerUID: ownerUID) != nil else { return false }
        return unlink(url.path) == 0
    }

    /// Reads the report from the file, or nil. It is opened without following links and without blocking, and checked on the
    /// open descriptor, so the file can't be swapped for another between the check and the read: it must be a regular file
    /// owned by `ownerUID` (the user the module runs as), with no read or write for the group or anyone else, no bigger than
    /// `maximumFileBytes`, of this version, and of the host named (its ID and start time). At most the cap plus one byte is
    /// read. Call it off the main actor.
    public static func read(
        at url: URL,
        host: Host,
        ownerUID: uid_t = getuid()
    ) -> NowPlayingReport? {
        checkedBytes(at: url, ownerUID: ownerUID).flatMap { decode($0, host: host) }
    }

    /// The file's bytes under every check `read(at:host:ownerUID:)` makes except the version and the host's.
    public static func checkedBytes(at url: URL, ownerUID: uid_t = getuid()) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == ownerUID,
              info.st_mode & 0o066 == 0,
              info.st_size > 0, info.st_size <= off_t(maximumFileBytes)
        else { return nil }
        return try? handle.read(upToCount: maximumFileBytes + 1)
    }
}
