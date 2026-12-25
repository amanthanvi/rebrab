import Foundation

/// The two system preference containers Rebrab writes.
public enum JournalContainer: String, Codable, Sendable, CaseIterable {
    /// `TrailingItemPreferredPositions` entries in `com.apple.MenuBar`, keyed by item key.
    case table
    /// `trackedApplications` isAllowed values in `group.com.apple.controlcenter`, keyed by bundle ID.
    case tracked
}

public struct JournalWrite: Codable, Sendable, Equatable {
    /// The entry's value immediately before this write; nil when the entry was absent.
    public var previous: PlistValue?
    /// The value written; nil when the write removed the entry.
    public var written: PlistValue?
    public var at: Date
    /// The build that wrote it: bundle ID, version and build number.
    public var writer: String?
    /// A reveal for `present`, to be undone right after: the intended state is still hidden.
    public var temporary: Bool?
    /// A temporary menu item position, written before the system table changes.
    /// Only its latest write may be reversed. Older journals have no such field.
    public var placement: TemporaryPosition?

    public init(previous: PlistValue?, written: PlistValue?, at: Date, writer: String? = nil, temporary: Bool? = nil) {
        self.previous = previous
        self.written = written
        self.at = at
        self.writer = writer
        self.temporary = temporary
    }
}

/// One order-table entry Rebrab moved.
public struct TouchedEntry: Codable, Sendable, Equatable {
    public var writes: [JournalWrite]
    /// The key was not in the snapshot (it appeared later).
    public var afterSnapshot: Bool?
    /// For such a key: the nearest snapshot key Rebrab had not moved left of it when Rebrab first moved it
    /// (else the nearest snapshot key; nil when none was).
    public var snapshotPredecessor: String?

    public init(writes: [JournalWrite], afterSnapshot: Bool? = nil, snapshotPredecessor: String? = nil) {
        self.writes = writes
        self.afterSnapshot = afterSnapshot
        self.snapshotPredecessor = snapshotPredecessor
    }
}

/// The order-table journal: the whole table before Rebrab's first write, and the entries Rebrab moved.
/// "Restore original layout" puts the snapshot back; see PositionTableStore.restore.
public struct TableJournal: Codable, Sendable, Equatable {
    public var original: [String: PlistValue]?
    public var touched: [String: TouchedEntry] = [:]

    public init() {}

    public var isEmpty: Bool { touched.isEmpty }

    /// Keeps each entry's first write, which holds what the key was before Rebrab moved it, and its two latest. Two,
    /// because closing a temporary position removes the latest one (finishTemporaryPosition) and the entry must then
    /// end with the write before it. Nothing reads the others, and every load decodes the whole file, so without this
    /// each move takes longer than the last.
    mutating func trimHistory() {
        for (key, entry) in touched where entry.writes.count > 3 {
            touched[key]?.writes = entry.writes.prefix(1) + entry.writes.suffix(2)
        }
    }
}

/// One trackedApplications Boolean Rebrab changed: previous and written values, compared exactly.
public struct JournalEntry: Codable, Sendable, Equatable {
    /// The switch write saved before a preference write, until its read-back confirms it.
    public var unconfirmedWrite: JournalWrite?
    public var originalBeforeFirstConfirmation: PlistValue?
    /// The first and latest confirmed writes. Empty until the first intent is verified.
    public var writes: [JournalWrite]

    /// The value before Rebrab's first write: what restore puts back.
    public var original: PlistValue? { writes.first?.previous ?? originalBeforeFirstConfirmation ?? unconfirmedWrite?.previous }
    public var lastWritten: PlistValue? { writes.last?.written }

    public var isAtOriginal: Bool {
        unconfirmedWrite == nil && original != nil && writes.last?.temporary != true && PlistValue.same(lastWritten, original)
    }

    public func holdsRebrabValue(_ current: PlistValue?) -> Bool {
        if let intent = unconfirmedWrite {
            return PlistValue.same(current, intent.previous) || PlistValue.same(current, intent.written)
        }
        return PlistValue.same(current, lastWritten)
    }
}

public struct RestorePlan: Sendable, Equatable {
    public struct Replay: Sendable, Equatable {
        public var key: String
        /// nil removes the entry (it was absent before Rebrab's first write).
        public var value: PlistValue?

        public init(key: String, value: PlistValue?) {
            self.key = key
            self.value = value
        }
    }

    public struct Skip: Sendable, Equatable {
        public var key: String
        public var reason: String

        public init(key: String, reason: String) {
            self.key = key
            self.reason = reason
        }
    }

    public var replay: [Replay] = []
    public var skipped: [Skip] = []
    /// Entries that already hold their original value: dropped without a write.
    public var alreadyRestored: [String] = []

    public init(replay: [Replay] = [], skipped: [Skip] = [], alreadyRestored: [String] = []) {
        self.replay = replay
        self.skipped = skipped
        self.alreadyRestored = alreadyRestored
    }
}

/// What Rebrab changed in the system containers, so "restore" can put back exactly those entries.
public struct Journal: Codable, Sendable, Equatable {
    /// 5: a tracked entry can hold only an unconfirmed write (no `writes` yet), which version 4 builds would take
    /// for an entry without an original. Those builds refuse a version 5 journal instead of changing it.
    /// 6 adds Apple visibility switches and temporary positions. Older builds must refuse the file while either is pending.
    public static let currentVersion = 6
    public var version = 5
    public var table = TableJournal()
    public var tracked: [String: JournalEntry] = [:]
    var appleSwitches: [AppleMenuSwitch: AppleSwitchEntry]?

    public init() {}

    public var isEmpty: Bool { table.isEmpty && tracked.isEmpty && appleHides.isEmpty }

    // MARK: Order table

    /// Records one table write. Call before the write reaches the container, with the table as read
    /// immediately before it; the first call keeps that table as the snapshot. A key not in the snapshot, the
    /// first time Rebrab moves it, records its nearest snapshot predecessor (among snapshot keys only). Every entry's
    /// history is trimmed first, so a key holds at most four writes.
    public mutating func recordTableWrite(before snapshot: PositionTable, changes: [PositionChange], writer: String? = nil, at: Date = Date()) {
        if table.original == nil { table.original = snapshot.raw }
        table.trimHistory()
        let original = table.original ?? [:]
        let touched = Set(table.touched.keys).union(changes.map(\.key.rawValue))
        for change in changes {
            let raw = change.key.rawValue
            if table.touched[raw] == nil {
                var entry = TouchedEntry(writes: [])
                if original[raw] == nil {
                    entry.afterSnapshot = true
                    let order = snapshot.leftToRight.map(\.key)
                    if let index = order.firstIndex(of: change.key) {
                        // Prefer a snapshot key Rebrab did not move (a moved one would drag this key along).
                        let left = order[..<index].reversed().filter { original[$0.rawValue] != nil }
                        entry.snapshotPredecessor = (left.first { !touched.contains($0.rawValue) } ?? left.first)?.rawValue
                    }
                }
                table.touched[raw] = entry
            }
            // A later edit owns this item. Drop the superseded presentation's copy of the table.
            if let last = table.touched[raw]?.writes.indices.last, table.touched[raw]?.writes[last].placement != nil {
                table.touched[raw]?.writes[last].placement = nil
            }
            table.touched[raw]?.writes.append(JournalWrite(previous: snapshot.raw[raw], written: change.to.map(PlistValue.real), at: at, writer: writer))
        }
    }

    /// Keys first seen after the snapshot that Rebrab moved, grouped by their snapshot predecessor, each group
    /// in the left-to-right order they had when first moved (ties by key), so restore is deterministic.
    public var lateKeys: [(key: ItemKey, predecessor: ItemKey?, firstValue: Double?)] {
        table.touched.filter { $0.value.afterSnapshot == true }
            .map { (ItemKey($0.key), $0.value.snapshotPredecessor.map(ItemKey.init), $0.value.writes.first?.previous?.number) }
            .sorted { a, b in
                if a.1?.rawValue != b.1?.rawValue { return (a.1?.rawValue ?? "") < (b.1?.rawValue ?? "") }
                if a.2 != b.2 { return (a.2 ?? -.infinity) > (b.2 ?? -.infinity) }
                return a.0 < b.0
            }
    }

    public mutating func removeTable(keys: some Sequence<String>) {
        for key in keys { table.touched[key] = nil }
        if table.touched.isEmpty { table.original = nil }
    }

    /// After a completed restore nothing of the order journal remains.
    public mutating func clearTable() { table = TableJournal() }

    // MARK: trackedApplications

    public mutating func beginTrackedWrite(
        bundleID: String, previous: Bool, intended: Bool, writer: String? = nil, temporary: Bool = false, at: Date = Date()
    ) {
        let intent = JournalWrite(previous: .bool(previous), written: .bool(intended), at: at, writer: writer, temporary: temporary ? true : nil)
        var entry = tracked[bundleID] ?? JournalEntry(writes: [])
        if entry.writes.isEmpty { entry.originalBeforeFirstConfirmation = entry.original ?? .bool(previous) }
        entry.unconfirmedWrite = intent
        tracked[bundleID] = entry
    }

    /// Called only after observing the switch value. A superseded plan keeps the confirmed entry.
    public mutating func verifyTrackedValue(bundleID: String, value: Bool, resolve: Bool) {
        guard var entry = tracked[bundleID] else { return }
        if let intent = entry.unconfirmedWrite {
            let observed = PlistValue.bool(value)
            let write = JournalWrite(
                previous: entry.writes.isEmpty ? entry.original : intent.previous, written: observed, at: intent.at, writer: intent.writer,
                temporary: PlistValue.same(observed, intent.written) ? intent.temporary : nil
            )
            entry.writes = entry.writes.first.map { [$0, write] } ?? [write]
            entry.unconfirmedWrite = nil
            entry.originalBeforeFirstConfirmation = nil
        }
        tracked[bundleID] = resolve && entry.isAtOriginal ? nil : entry
    }

    /// Records a confirmed write in one step, compacted: an entry keeps its first write (which holds the original
    /// value) and its latest. A write that puts the original value back, other than a Present's temporary one, ends
    /// the entry. Tests and fixtures build journals with it; the stores stage each write with `beginTrackedWrite`
    /// and confirm it with `verifyTrackedValue`.
    public mutating func recordTrackedWrite(bundleID: String, previous: Bool, written: Bool, writer: String? = nil,
                                            temporary: Bool = false, at: Date = Date()) {
        let write = JournalWrite(previous: .bool(previous), written: .bool(written), at: at, writer: writer, temporary: temporary ? true : nil)
        guard let first = tracked[bundleID]?.writes.first else {
            tracked[bundleID] = JournalEntry(writes: [write])
            return
        }
        if !temporary, PlistValue.same(write.written, first.previous) {
            tracked[bundleID] = nil
            return
        }
        tracked[bundleID]?.writes = [first, write]
    }

    /// Entries whose current value is still Rebrab's go back to their original value; the others are listed.
    public func trackedRestorePlan(current: (String) -> PlistValue?, force: Bool = false) -> RestorePlan {
        var plan = RestorePlan()
        for (key, entry) in tracked.sorted(by: { $0.key < $1.key }) {
            let now = current(key)
            if PlistValue.same(now, entry.original) {
                plan.alreadyRestored.append(key)
            } else if force || entry.holdsRebrabValue(now) {
                plan.replay.append(.init(key: key, value: entry.original))
            } else {
                plan.skipped.append(.init(key: key, reason: "now \(now.map(String.init(describing:)) ?? "absent"), Rebrab wrote \(entry.lastWritten.map(String.init(describing:)) ?? "absent")"))
            }
        }
        return plan
    }

    public mutating func removeTracked(keys: some Sequence<String>) {
        for key in keys { tracked[key] = nil }
    }

    /// Bundle IDs whose journal shows a hide or an interrupted attempt to hide.
    /// A `present` reveal counts as hidden: it is undone right after, and if the process died first the
    /// app is still meant to be hidden.
    public var perAppHidden: [String] {
        tracked.filter { _, entry in
            entry.lastWritten == .bool(false) || entry.unconfirmedWrite?.written == .bool(false) || entry.writes.last?.temporary == true
        }.map(\.key).sorted()
    }

    /// Apps left revealed by a `present` that did not finish, including one whose reveal was never confirmed.
    public var perAppRevealedByPresent: [String] {
        tracked.filter { $0.value.writes.last?.temporary == true || $0.value.unconfirmedWrite?.temporary == true }.map(\.key).sorted()
    }

    /// Of those, the reveals whose effect is unknown: the process stopped before reading the switch back.
    public var perAppRevealUnconfirmed: [String] {
        tracked.filter { $0.value.unconfirmedWrite?.temporary == true }.map(\.key).sorted()
    }
}

extension PlistValue {
    /// Equality that treats integer and real numbers with the same value as equal.
    public static func same(_ lhs: PlistValue?, _ rhs: PlistValue?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case (let l?, let r?): l == r || (l.number != nil && l.number == r.number)
        default: false
        }
    }
}

/// The journal file. Writes are atomic (temporary file, fsync, rename) so a crash never leaves half a journal.
public enum JournalError: Error, Equatable, CustomStringConvertible {
    case newerVersion(Int)
    /// The journal could not be decoded and was moved aside. Writes and restore refuse to run until it is
    /// acknowledged, so a later write cannot quietly adopt the current table as the original.
    case quarantined(path: String)

    public var description: String {
        switch self {
        case .newerVersion(let version): "the journal was written by a newer build (version \(version)); this build will not change it"
        case .quarantined(let path): "the journal could not be read and was moved to \(path); restore cannot use it. Review it, then run `journal ack-quarantine` (writes are refused until then)"
        }
    }
}

/// The journal file. Every load-modify-save holds the mechanism lock; writes are atomic (temporary file,
/// fsync, rename). A journal that cannot be decoded is moved aside and reported, every time, until acknowledged;
/// one from a newer build is refused rather than overwritten.
public struct JournalStore: Sendable {
    public let url: URL
    public let lock: MechanismLock

    public init(url: URL, lock: MechanismLock) {
        self.url = url
        self.lock = lock
    }

    var directory: URL { url.deletingLastPathComponent() }

    /// Quarantined journals not yet acknowledged.
    public func pendingQuarantines() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("journal.corrupt-") && $0.hasSuffix(".json") && !$0.hasSuffix(".acknowledged.json") }
            .sorted().map { directory.appendingPathComponent($0) }
    }

    /// Marks quarantined journals as reviewed (renamed to `*.acknowledged.json`, kept on disk).
    @discardableResult
    public func acknowledgeQuarantine() throws -> [URL] {
        try lock.withLock {
            try pendingQuarantines().map { file in
                let acknowledged = file.deletingPathExtension().appendingPathExtension("acknowledged.json")
                try FileManager.default.moveItem(at: file, to: acknowledged)
                return acknowledged
            }
        }
    }

    /// Result of inspecting the journal on disk without mutating or quarantining it.
    public enum JournalInspection: Equatable, Sendable {
        case loaded(Journal)
        case pendingQuarantine(path: String)
        case corrupt(detail: String)
        case newerVersion(Int)
        case unreadable(detail: String)
    }

    /// Reads the journal without moving or quarantining anything on disk.
    /// Callers that already hold `lock` or must not touch the shared directory during coexistence use this.
    public func inspectLocked() -> JournalInspection {
        if let pending = pendingQuarantines().first {
            return .pendingQuarantine(path: pending.path)
        }
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        guard type != nil || FileManager.default.fileExists(atPath: url.path) else {
            return .loaded(Journal())
        }
        guard type == .typeRegular else {
            return .corrupt(detail: "journal is not a regular file")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .unreadable(detail: error.localizedDescription)
        }
        struct Version: Decodable { var version: Int? }
        if let version = try? JSONDecoder().decode(Version.self, from: data).version, version > Journal.currentVersion {
            return .newerVersion(version)
        }
        do {
            let journal = try JSONDecoder.journal.decode(Journal.self, from: data)
            guard journal.version >= 1 else {
                return .corrupt(detail: "journal version \(journal.version) is unsupported")
            }
            return .loaded(journal)
        } catch {
            return .corrupt(detail: error.localizedDescription)
        }
    }

    /// Acquires `lock` and reads the journal without quarantining or mutating anything on disk.
    public func inspect() throws -> JournalInspection {
        try lock.withLock { inspectLocked() }
    }

    public func load() throws -> Journal {
        try lock.withLock {
            if let pending = pendingQuarantines().first { throw JournalError.quarantined(path: pending.path) }
            // The file's own type (lstat): a symbolic link is never followed, even a dangling one.
            let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
            guard type != nil || FileManager.default.fileExists(atPath: url.path) else { return Journal() }
            let data = type == .typeRegular ? try Data(contentsOf: url) : Data()
            struct Version: Decodable { var version: Int? }
            if let version = try? JSONDecoder().decode(Version.self, from: data).version, version > Journal.currentVersion {
                throw JournalError.newerVersion(version)
            }
            do {
                // Anything but a plain file, or a version no build wrote, is unreadable like a damaged file.
                guard type == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
                let journal = try JSONDecoder.journal.decode(Journal.self, from: data)
                guard journal.version >= 1 else { throw CocoaError(.fileReadCorruptFile) }
                return journal
            } catch {
                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                let aside = directory.appendingPathComponent("journal.corrupt-\(stamp).json")
                try FileManager.default.moveItem(at: url, to: aside)
                throw JournalError.quarantined(path: aside.path)
            }
        }
    }

    /// What tells one saved journal from the next without reading it: the file's number, size and modification
    /// date (lstat), all nil when there is no file. A save renames a new file in, so every save changes it.
    public struct FileSignature: Equatable, Sendable {
        public var number: Int?
        public var size: Int?
        public var modified: Date?
    }

    public func fileSignature() -> FileSignature {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return FileSignature(number: attributes?[.systemFileNumber] as? Int, size: attributes?[.size] as? Int,
                             modified: attributes?[.modificationDate] as? Date)
    }

    /// Reads the journal without the lock and without setting anything aside, for a cache read often: nil
    /// whenever `load` would throw (a pending quarantine, anything but a plain file, a damaged file, or a version
    /// this build can't read). A save renames a complete file in, so a read never sees half of one.
    public func peek() -> Journal? {
        guard pendingQuarantines().isEmpty else { return nil }
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        guard let type else { return FileManager.default.fileExists(atPath: url.path) ? nil : Journal() }
        guard type == .typeRegular, let data = try? Data(contentsOf: url),
              let journal = try? JSONDecoder.journal.decode(Journal.self, from: data),
              (1 ... Journal.currentVersion).contains(journal.version)
        else { return nil }
        return journal
    }

    public func save(_ journal: Journal) throws {
        try lock.withLock {
            if journal.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                return
            }
            // Older builds would lose either marker on their next unrelated save.
            var journal = journal
            journal.version = journal.appleHides.isEmpty && journal.pendingPosition == nil ? 5 : Journal.currentVersion
            let data = try JSONEncoder.journal.encode(journal)
            try AtomicFile.write(data, to: url)
        }
    }

    /// Loads, lets body change the journal, and saves the result if it changed, all under the lock.
    @discardableResult
    public func update<T>(_ body: (inout Journal) throws -> T) throws -> T {
        try lock.withLock {
            var journal = try load()
            let before = journal
            let result = try body(&journal)
            if journal != before { try save(journal) }
            return result
        }
    }
}

public enum AtomicFile {
    public static func write(_ data: Data, to url: URL, permissions: Int = 0o600) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: permissions]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            if rename(temporary.path, url.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

extension JSONEncoder {
    static var journal: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var journal: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
