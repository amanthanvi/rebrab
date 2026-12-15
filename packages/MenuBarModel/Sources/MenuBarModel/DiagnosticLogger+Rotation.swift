//
//  DiagnosticLogger+Rotation.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

public extension DiagnosticLogger {
    /// How log files rotate and how long they are kept: Thaw 2's settings.
    struct RotationPolicy: Equatable, Sendable {
        /// Rotate once the file reaches this size; 0 turns size rotation off.
        public var maxFileSizeBytes: UInt64
        /// Rotate this long after the file was opened; 0 turns time rotation off.
        public var rotationInterval: TimeInterval
        /// Delete files older than this many days.
        public var retentionDays: Int
        /// Never keep more files than this, so a small size limit can't pile up hundreds.
        public var maxFileCount: Int

        public init(maxFileSizeBytes: UInt64 = 0, rotationInterval: TimeInterval = 0, retentionDays: Int = 2, maxFileCount: Int = 50) {
            self.maxFileSizeBytes = maxFileSizeBytes
            self.rotationInterval = rotationInterval
            self.retentionDays = retentionDays
            self.maxFileCount = maxFileCount
        }

        /// Far above what Settings offers: they only keep stored values from overflowing.
        static let maxRetentionDays = 3650
        static let maxRetainedFileCount = 10000
        static let maxRotationInterval: TimeInterval = 365 * 86400
        static let maxSizeBytes: UInt64 = 1 << 40

        /// A negative retention or a zero count would delete every log, so each field is held in range.
        public func sanitized() -> RotationPolicy {
            var policy = self
            policy.retentionDays = retentionDays.clamped(min: 1, max: Self.maxRetentionDays)
            policy.maxFileCount = maxFileCount.clamped(min: 1, max: Self.maxRetainedFileCount)
            policy.maxFileSizeBytes = min(maxFileSizeBytes, Self.maxSizeBytes)
            policy.rotationInterval = rotationInterval.isFinite ? min(max(0, rotationInterval), Self.maxRotationInterval) : 0
            return policy
        }
    }
}

extension DiagnosticLogger {
    /// The app's rotation and retention, or nil in a process that only appends.
    public var rotationPolicy: RotationPolicy? {
        policyLock.withLock { $0 }
    }

    /// Sets how files rotate and how long they are kept, and prunes by it now.
    public func setRotationPolicy(_ policy: RotationPolicy) {
        policyLock.withLock { $0 = policy.sanitized() }
        if isEnabled {
            pruneOldLogFiles(in: logDirectory)
        }
    }

    /// Deletes the files the app's retention no longer covers; the current file always stays.
    func pruneOldLogFiles(in directory: URL) {
        guard let policy = rotationPolicy else { return }
        writeQueue.async { [weak self] in
            guard let self else { return }
            let logs = Self.generatedLogs(in: directory)
            let protected = Set([currentLogFile].compactMap(\.self))
            let staleLogs = Self.filesToPrune(logs, retentionDays: policy.retentionDays, maxCount: policy.maxFileCount, now: Date(), protected: protected)
            var removedLogs = 0
            for file in staleLogs {
                do {
                    try FileManager.default.removeItem(at: file)
                    removedLogs += 1
                } catch {
                    osLog.warning("Failed to remove old log file: \(Self.errorCode(error), privacy: .public)")
                }
            }
            if removedLogs > 0 {
                osLog.debug("Removed \(removedLogs) old log file(s)")
            }
            let dumpRetentionDays = min(policy.retentionDays, Self.itemDumpRetentionDays)
            _ = Self.pruneItemDumps(in: directory, retentionDays: dumpRetentionDays, maxCount: Self.itemDumpMaxCount)
        }
    }

    /// Starts a new file once the current one is too big or too old. Runs on the write queue.
    func rotateIfNeeded(afterWriting written: UInt64) {
        guard let policy = rotationPolicy, policy.maxFileSizeBytes > 0 || policy.rotationInterval > 0, let file = currentLogFile
        else { return }
        let size = fileSize(of: file, afterWriting: written, limit: policy.maxFileSizeBytes)
        let openedAt = segmentOpenedAtLock.withLock { $0 } ?? Date()
        guard Self.shouldRotate(policy: policy, fileSize: size, openFor: Date().timeIntervalSince(openedAt)) else { return }
        closeLogFile()
        // Logging can be turned off from another thread while this runs. That closes the file this
        // read above, so a new one opened here would stay open with nothing left to close it.
        guard isEnabled else { return }
        openLogFile()
        if !isEnabled {
            closeLogFile()
        }
    }

    /// Counts this process's writes, rereading the size from disk now and then because the XPC service appends too.
    private func fileSize(of file: URL, afterWriting written: UInt64, limit: UInt64) -> UInt64 {
        let counted = fileSizeLock.withLock { $0.adding(written, limit: limit) }
        guard counted.needsCheck else { return counted.bytes }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? counted.bytes
        fileSizeLock.withLock { $0 = FileSizeCount(bytes: size) }
        return size
    }
}

nonisolated extension DiagnosticLogger {
    /// The current file's size as last read from disk plus what this process wrote since.
    struct FileSizeCount: Equatable {
        /// How many bytes this process writes before reading the size from disk again.
        static let checkInterval: UInt64 = 64 * 1024

        var bytes: UInt64 = 0
        var sinceCheck: UInt64 = 0

        /// Adds a write and says whether the size should be read from disk:
        /// never without a size limit, otherwise at the limit or every checkInterval bytes.
        mutating func adding(_ written: UInt64, limit: UInt64) -> (bytes: UInt64, needsCheck: Bool) {
            bytes += written
            sinceCheck += written
            let needsCheck = limit > 0 && (bytes >= limit || sinceCheck >= Self.checkInterval)
            return (bytes, needsCheck)
        }
    }

    static func shouldRotate(policy: RotationPolicy, fileSize: UInt64, openFor: TimeInterval) -> Bool {
        (policy.maxFileSizeBytes > 0 && fileSize >= policy.maxFileSizeBytes)
            || (policy.rotationInterval > 0 && openFor >= policy.rotationInterval)
    }

    /// The files retention no longer covers, newest first: older than retentionDays,
    /// or past maxCount. protected files may still be open, so they stay and count.
    static func filesToPrune(
        _ files: [(url: URL, created: Date)],
        retentionDays: Int,
        maxCount: Int,
        now: Date,
        protected: Set<URL>
    ) -> [URL] {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86400)
        let cap = max(0, maxCount)
        let allowance = cap > protected.count ? cap - protected.count : 0
        let candidates = files
            .filter { !protected.contains($0.url) }
            .sorted { lhs, rhs in
                lhs.created == rhs.created ? lhs.url.path < rhs.url.path : lhs.created > rhs.created
            }
        var kept = 0
        var stale: [URL] = []
        for file in candidates {
            if file.created < cutoff || kept >= allowance {
                stale.append(file.url)
            } else {
                kept += 1
            }
        }
        return stale
    }

    /// App-generated item dump file naming and retention defaults.
    public static let itemDumpPrefix = "item-dump-"
    public static let itemDumpExtension = "json"
    public static let itemDumpMaxCount = 5
    public static let itemDumpRetentionDays = 2

    /// Whether `url` is an app-generated item dump (`item-dump-*.json`), distinct from `.log` files.
    public static func isItemDumpFile(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(itemDumpPrefix) && url.pathExtension == itemDumpExtension
    }

    /// The item dumps retention no longer covers, keeping protected files (such as the dump just written for a callback).
    public static func itemDumpsToPrune(
        _ files: [(url: URL, created: Date)],
        retentionDays: Int = itemDumpRetentionDays,
        maxCount: Int = itemDumpMaxCount,
        now: Date = Date(),
        protected: Set<URL> = []
    ) -> [URL] {
        let dumps = files.filter { isItemDumpFile($0.url) }
        return filesToPrune(dumps, retentionDays: retentionDays, maxCount: maxCount, now: now, protected: protected)
    }

    /// Removes aged-out or excess `item-dump-*.json` files in `directory`, keeping `protected` files intact.
    @discardableResult
    public static func pruneItemDumps(
        in directory: URL,
        retentionDays: Int = itemDumpRetentionDays,
        maxCount: Int = itemDumpMaxCount,
        now: Date = Date(),
        protected: Set<URL> = []
    ) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        let dumps = files.filter(isItemDumpFile).map { url in
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let created = values?.creationDate ?? values?.contentModificationDate ?? .distantPast
            return (url: url, created: created)
        }
        let protectedPaths = Set(protected.map(\.standardizedFileURL))
        let normalizedDumps = dumps.map { (url: $0.url.standardizedFileURL, created: $0.created) }
        let stale = filesToPrune(normalizedDumps, retentionDays: retentionDays, maxCount: maxCount, now: now, protected: protectedPaths)
        var removed = 0
        for file in stale {
            do {
                try FileManager.default.removeItem(at: file)
                removed += 1
            } catch {
                shared.osLog.warning("Failed to remove old item dump: \(errorCode(error), privacy: .public)")
            }
        }
        if removed > 0 {
            shared.osLog.debug("Removed \(removed) old item dump(s)")
        }
        return removed
    }

    /// directory/item-dump-<timestamp>.json, or -2.json and on when that is taken.
    public static func uniqueItemDumpURL(in directory: URL, timestamp: Int, exists: (URL) -> Bool) -> URL {
        let baseName = "\(itemDumpPrefix)\(timestamp)"
        let base = directory.appendingPathComponent("\(baseName).\(itemDumpExtension)")
        guard exists(base) else { return base }
        var suffix = 2
        while exists(directory.appendingPathComponent("\(baseName)-\(suffix).\(itemDumpExtension)")) {
            suffix += 1
        }
        return directory.appendingPathComponent("\(baseName)-\(suffix).\(itemDumpExtension)")
    }

    /// directory/baseName.log, or baseName_2.log and on when that is taken.
    static func uniqueLogFileURL(in directory: URL, baseName: String, exists: (URL) -> Bool) -> URL {
        let base = directory.appendingPathComponent("\(baseName).log")
        guard exists(base) else { return base }
        var suffix = 2
        while exists(directory.appendingPathComponent("\(baseName)_\(suffix).log")) {
            suffix += 1
        }
        return directory.appendingPathComponent("\(baseName)_\(suffix).log")
    }
}
