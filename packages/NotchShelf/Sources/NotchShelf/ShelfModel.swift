//
//  ShelfModel.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import Observation

/// What the shelf holds while the module runs: the list, saved in the module's defaults after
/// every change, its retention, and one timer for the next expiry. Nothing polls.
@MainActor
@Observable
public final class ShelfModel {
    /// Stored keys, under the module's own defaults namespace. Never rename one.
    enum Key {
        static let contents = "contents"
        static let retention = "retention"
        static let showsAirDrop = "showsAirDrop"
    }

    public private(set) var contents: ShelfContents
    private var currentRetention: ShelfRetention
    public var retention: ShelfRetention {
        get { currentRetention }
        set {
            guard !isStopped else { return }
            currentRetention = newValue
            defaults.set(newValue.rawValue, forKey: Key.retention)
            expire()
        }
    }

    /// Whether the tray shows an AirDrop target (NS-SHELF-006).
    public var showsAirDrop: Bool {
        get { airDropEnabled }
        set {
            guard !isStopped else { return }
            airDropEnabled = newValue
            defaults.set(newValue, forKey: Key.showsAirDrop)
        }
    }

    private var airDropEnabled: Bool
    private(set) var isStopped = false
    var issue: ShelfIssue?
    @ObservationIgnored let services: ShelfFileServices
    @ObservationIgnored let storage: ShelfStorage
    @ObservationIgnored private let defaults: NotchDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored let log: (NotchLogLevel, String) -> Void
    @ObservationIgnored private var expiryTask: Task<Void, Never>?

    init(
        defaults: NotchDefaults,
        storage: ShelfStorage,
        now: @escaping () -> Date,
        log: @escaping (NotchLogLevel, String) -> Void,
        services: ShelfFileServices = ShelfFileServices()
    ) {
        self.defaults = defaults
        self.storage = storage
        self.now = now
        self.log = log
        self.services = services
        contents = ShelfContents.decoded(defaults.data(forKey: Key.contents))
        currentRetention = defaults.string(forKey: Key.retention).flatMap(ShelfRetention.init(rawValue:)) ?? .default
        airDropEnabled = defaults.bool(forKey: Key.showsAirDrop, default: true)
    }

    public var items: [ShelfItem] {
        contents.items
    }

    /// The launch's look at the files, running off the main actor; tests await it.
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    /// Drops what expired while Rebrab wasn't running, then looks at every file off the main
    /// actor, since a bookmark can name a volume that is slow to answer. A stored copy that is
    /// gone leaves; a bookmark that can't be resolved stays, drawn as missing, until it expires,
    /// since its volume may come back. Fresh bookmarks are saved for files that moved, and
    /// promise folders nothing refers to are deleted.
    func load() {
        guard !isStopped else { return }
        expire()
        let items = contents.items
        let storage = storage
        loadTask = Task { [weak self] in
            let resolved = await Task.detached(priority: .utility) {
                items.map { (id: $0.id, resolution: storage.resolve($0)) }
            }.value
            self?.applyLoad(resolved)
        }
    }

    private func applyLoad(_ resolved: [(id: UUID, resolution: (url: URL, refreshed: ShelfItem.Source?)?)]) {
        guard !isStopped else { return }
        var items = contents.items
        var changed = false
        var unresolved = 0
        for (id, resolution) in resolved {
            // An item added or removed since the look began is left as it is now.
            guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
            if let refreshed = resolution?.refreshed {
                items[index].source = refreshed
                changed = true
            } else if resolution == nil {
                if items[index].isOwnedCopy {
                    log(.info, "a stored file is gone; it leaves the shelf")
                    storage.deleteOwned(items.remove(at: index))
                    changed = true
                } else {
                    unresolved += 1
                }
            }
        }
        if unresolved > 0 {
            log(.info, "\(unresolved) file(s) can't be found now; they stay until they expire")
        }
        if changed {
            contents = ShelfContents(items: items)
            save()
            scheduleExpiry()
        }
        let swept = storage.sweepOrphans(keeping: contents.items)
        if swept > 0 {
            log(.info, "deleted \(swept) shelf folder(s) nothing referred to")
        }
    }

    /// Stops the timer. A promise that finishes after this deletes what it wrote.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        issue = nil
        loadTask?.cancel()
        addTask?.cancel()
        expiryTask?.cancel()
        expiryTask = nil
        ShelfQuickLook.shared.close()
    }

    // MARK: Adding

    /// Adds files from disk as bookmarks. Returns how many were taken, at once, so a drop can be
    /// accepted. A file already on the shelf (the same file, links followed) isn't added again: its
    /// tile moves to the newest place, its retention starts again and its bookmark is made fresh.
    ///
    /// Telling whether a file is already there resolves the shelf's bookmarks, which can wait on a
    /// slow volume, so that runs off the main actor (`addTask`, which tests await); the tiles change
    /// once it's done. Adds run in order, each seeing the tiles the one before it left.
    @discardableResult
    public func add(fileURLs urls: [URL]) -> Int {
        guard !isStopped else { return 0 }
        var taken: [(url: URL, source: ShelfItem.Source)] = []
        for url in urls where url.isFileURL {
            do {
                try taken.append((url, storage.bookmark(for: url)))
            } catch {
                logFileError("couldn't bookmark a dropped file", error)
            }
        }
        guard !taken.isEmpty else { return 0 }
        let previous = addTask
        let storage = storage
        addTask = Task { [weak self] in
            await previous?.value
            guard self?.isStopped == false, let bookmarks = self?.contents.items.filter({ !$0.isOwnedCopy }) else { return }
            let urls = taken.map(\.url)
            let paths = await Task.detached(priority: .userInitiated) {
                ShelfAddMatch(bookmarks: bookmarks, newFiles: urls, storage: storage)
            }.value
            self?.applyAdd(taken, paths: paths)
        }
        return taken.count
    }

    /// The adds that ran off the main actor, in order; tests await it.
    @ObservationIgnored private(set) var addTask: Task<Void, Never>?

    private func applyAdd(_ taken: [(url: URL, source: ShelfItem.Source)], paths: ShelfAddMatch) {
        guard !isStopped else { return }
        var known = paths.existing
        for (index, file) in taken.enumerated() {
            let path = paths.new[index]
            if let match = known.first(where: { $0.path == path }), contents.items.contains(where: { $0.id == match.id }) {
                refresh(match.id, source: file.source)
            } else {
                let item = ShelfItem(name: file.url.lastPathComponent, addedAt: now(), source: file.source)
                insert(item)
                known.append((item.id, path))
            }
        }
    }

    /// Adds a promised file once its app has written it into the Shelf folder.
    @discardableResult
    public func addReceivedPromise(_ file: URL, contentHash: String? = nil) -> Bool {
        guard !isStopped, let path = storage.storedPath(of: file), let entry = storage.ownedEntry(at: path) else { return false }
        return addReceivedPromise(entry, contentHash: contentHash)
    }

    /// A copy whose contents match one already on the Shelf refreshes that tile.
    @discardableResult
    func addReceivedPromise(_ entry: ShelfEntry, contentHash: String?) -> Bool {
        guard !isStopped, let path = storage.storedPath(of: entry.url), entry.stillExists else { return false }
        if let contentHash, let existing = contents.items.first(where: { $0.isOwnedCopy && $0.contentHash == contentHash }) {
            if existing.source != .stored(path) { ShelfTransfer.delete(entry) }
            refresh(existing.id)
        } else {
            insert(ShelfItem(name: entry.name, addedAt: now(), source: .stored(path), contentHash: contentHash))
        }
        return true
    }

    private func refresh(_ id: UUID, source: ShelfItem.Source? = nil) {
        var updated = contents
        guard updated.refresh(id, at: now(), source: source) else { return }
        contents = updated
        save()
        scheduleExpiry()
    }

    // MARK: Removing

    /// Removes an item: from the close mark with Option held, after a successful drag out, or by
    /// expiry. Only the shelf's own copy of a promised file is deleted; an original never is.
    public func remove(_ id: UUID) {
        drop(id)
    }

    public func removeAll() {
        for item in contents.items {
            drop(item.id)
        }
    }

    // MARK: Using

    /// A retained view can outlive a tile or even the whole session. Only the current record
    /// may supply a file, including after a bookmark refresh under the same ID.
    func currentItem(_ id: UUID) -> ShelfItem? {
        guard !isStopped else { return nil }
        return items.first { $0.id == id }
    }

    /// The item's file without changing the shelf, for drawing it.
    public func peekURL(for item: ShelfItem) -> URL? {
        currentItem(item.id).flatMap { storage.resolve($0)?.url }
    }

    /// The item's file, its bookmark refreshed if it went stale; nil when the file is gone.
    public func url(for item: ShelfItem) -> URL? {
        guard let item = currentItem(item.id) else { return nil }
        guard let resolved = storage.resolve(item) else {
            issue = .file
            return nil
        }
        if let refreshed = resolved.refreshed, let index = contents.items.firstIndex(where: { $0.id == item.id }) {
            var items = contents.items
            items[index].source = refreshed
            contents = ShelfContents(items: items)
            save()
        }
        return resolved.url
    }

    // MARK: Private

    private func insert(_ item: ShelfItem) {
        var updated = contents
        let dropped = updated.add(item)
        contents = updated
        dropped.forEach(discard)
        save()
        scheduleExpiry()
    }

    private func drop(_ id: UUID) {
        guard !isStopped else { return }
        var updated = contents
        guard let item = updated.remove(id) else { return }
        contents = updated
        discard(item)
        save()
        scheduleExpiry()
    }

    private func expire() {
        var updated = contents
        let expired = updated.expire(at: now(), retention: retention)
        if !expired.isEmpty {
            contents = updated
            expired.forEach(discard)
            save()
        }
        scheduleExpiry()
    }

    /// Quick Look closes and storage deletes the copy once all outgoing drags are done.
    private func discard(_ item: ShelfItem) {
        closeQuickLook(for: item)
        storage.deleteOwned(item)
    }

    private func closeQuickLook(for item: ShelfItem) {
        // Resolving a bookmark costs a lookup; skip it while Quick Look shows nothing.
        guard ShelfQuickLook.shared.url != nil, let url = storage.resolve(item)?.url else { return }
        ShelfQuickLook.shared.close(showing: url)
    }

    private func save() {
        defaults.set(contents.encoded(), forKey: Key.contents)
    }

    /// One timer, for the next item to expire; none with an empty shelf.
    private func scheduleExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let next = contents.nextExpiry(retention: retention) else { return }
        let wait = max(1, next.timeIntervalSince(now()))
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(min(60, wait / 10)))
            guard !Task.isCancelled else { return }
            self?.expire()
        }
    }
}

/// Where the shelf's bookmarks and a drop's files are on disk, every link resolved, worked out off
/// the main actor. A bookmark that can't be resolved has no path, so it matches nothing.
struct ShelfAddMatch: Sendable {
    let existing: [(id: UUID, path: String)]
    let new: [String]

    init(bookmarks: [ShelfItem], newFiles: [URL], storage: ShelfStorage) {
        existing = bookmarks.compactMap { item in storage.resolve(item).map { (item.id, Self.path(of: $0.url)) } }
        new = newFiles.map(Self.path(of:))
    }

    static func path(of url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
