//
//  DiagnosticLogger.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import OSLog
import Synchronization

/// Writes diagnostic log messages to a file on disk when enabled, so users
/// can capture detailed logs for troubleshooting without a debug build.
///
/// Log files are written to ~/Library/Logs/Rebrab/.
public final class DiagnosticLogger: Sendable {
    public static let shared = DiagnosticLogger()

    /// Whether diagnostic logging to file is currently enabled.
    private let enabled = Atomic<Bool>(false)

    public var isEnabled: Bool {
        get { enabled.load(ordering: .acquiring) }
        set {
            let oldValue = enabled.exchange(newValue, ordering: .acquiringAndReleasing)
            if newValue, !oldValue {
                openLogFile()
            } else if !newValue, oldValue {
                closeLogFile()
            }
        }
    }

    /// Optional isolated log directory for unit tests so `DiagnosticLogger.shared` stays untouched.
    private let overrideLogDirectory: URL?

    /// The directory where log files are stored.
    public var logDirectory: URL {
        overrideLogDirectory ?? Self.logDirectory(environment: ProcessInfo.processInfo.environment)
    }

    /// Test runs log to a temporary folder, so they never rotate a person's own logs out of ~/Library/Logs/Rebrab.
    public static func logDirectory(environment: [String: String]) -> URL {
        if TestHostEnvironment.isActive(environment) {
            return FileManager.default.temporaryDirectory.appendingPathComponent("ThawTestLogs", isDirectory: true)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Rebrab", isDirectory: true)
    }

    /// Returns the most recent log file in the log directory, if any.
    public var latestLogFile: URL? {
        Self.generatedLogs(in: logDirectory).max { $0.created < $1.created }?.url
    }

    /// Settings, retention and export all recognize the same filenames.
    static func generatedLogs(in directory: URL) -> [(url: URL, created: Date)] {
        let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: .skipsHiddenFiles
        )) ?? []
        return contents.compactMap { url in
            guard isGeneratedLogFileName(url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let created = values.creationDate else { return nil }
            return (url, created)
        }
    }

    /// The current log file URL, if logging is active.
    private let currentLogFileLock = OSAllocatedUnfairLock<URL?>(initialState: nil)

    public var currentLogFile: URL? {
        currentLogFileLock.withLock { $0 }
    }

    /// The file handle for writing.
    private let fileHandleLock = OSAllocatedUnfairLock<FileHandle?>(initialState: nil)

    /// Set by the app only, so a helper sharing the file never rotates or prunes it.
    let policyLock = OSAllocatedUnfairLock<RotationPolicy?>(initialState: nil)

    /// When the current file was opened, for rotation by time.
    let segmentOpenedAtLock = OSAllocatedUnfairLock<Date?>(initialState: nil)

    /// The current file's size as this process last knew it, for rotation by size.
    let fileSizeLock = OSAllocatedUnfairLock(initialState: FileSizeCount())

    /// Internal logger for DiagnosticLogger's own messages.
    let osLog = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab",
        category: "DiagnosticLogger"
    )

    /// Timestamp in each log line: yyyy-MM-dd HH:mm:ss.SSS, local time.
    ///
    /// A format style is Sendable, so unlike DateFormatter it can be shared
    /// by every thread that logs without a lock.
    private static let timestampStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    /// Timestamp in log file names: yyyy-MM-dd_HH-mm-ss, local time.
    private static let fileNameStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    static let logCreationAttempts = 64

    /// Only names minted by this logger belong in a support archive. A user can
    /// save other logs or a copy of their item list in the same folder.
    public static func isGeneratedLogFileName(_ name: String) -> Bool {
        guard let match = name.wholeMatch(of: /thaw_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(?:_([1-9][0-9]*))?\.log/) else { return false }
        guard let suffix = match.1 else { return true }
        guard let attempt = Int(suffix) else { return false }
        return (2 ... logCreationAttempts).contains(attempt)
    }

    /// Serial queue for file I/O.
    let writeQueue = DispatchQueue(
        label: "com.amanthanvi.rebrab.DiagnosticLogger.writeQueue",
        qos: .utility
    )

    private init() {
        overrideLogDirectory = nil
    }

    /// Creates an isolated logger rooted in a scratch directory for tests.
    public init(forTestingLogDirectory logDirectory: URL) {
        overrideLogDirectory = logDirectory
    }

    package init(isolatedForTesting _: Bool) {
        overrideLogDirectory = nil
    }

    // MARK: - File Management

    /// Enables diagnostic logging using an existing log file inside the log directory chosen by another
    /// process. Never creates missing files or directories and refuses symlinks and hard links.
    @discardableResult
    public func attachToLogFile(named fileName: String) -> Bool {
        attachToLogFile(named: fileName, in: logDirectory)
    }

    /// Enables diagnostic logging using a log file URL inside the log directory chosen by another
    /// process. Never creates missing files or directories and refuses symlinks and hard links.
    @discardableResult
    public func attachToFile(at fileURL: URL) -> Bool {
        attachToFile(at: fileURL, in: logDirectory)
    }

    @discardableResult
    package func attachToFile(at fileURL: URL, in directory: URL) -> Bool {
        guard let fileName = Self.confinedLogFileName(for: fileURL, in: directory) else {
            refuseAttach(reason: "path outside log directory")
            return false
        }
        return attachToLogFile(named: fileName, in: directory)
    }

    @discardableResult
    package func attachToLogFile(named fileName: String, in directory: URL) -> Bool {
        guard let validName = Self.validatedLogFileName(fileName) else {
            refuseAttach(reason: "invalid log file name")
            return false
        }
        if enabled.exchange(false, ordering: .acquiringAndReleasing) {
            closeLogFile()
        }
        guard let opened = Self.openExistingConfinedLogFile(named: validName, in: directory) else {
            osLog.warning("Refused diagnostic log attach: confined open failed")
            return false
        }
        let targetURL = directory.appendingPathComponent(validName)
        enabled.store(true, ordering: .releasing)
        activateOpenedLogFile(fd: opened.fd, fileURL: targetURL, initialSize: opened.size, directory: directory)
        return true
    }

    private func refuseAttach(reason: StaticString) {
        if enabled.exchange(false, ordering: .acquiringAndReleasing) {
            closeLogFile()
        }
        osLog.warning("Refused diagnostic log attach: \(reason)")
    }

    /// Creates the log directory if needed and opens a freshly minted
    /// log file using `O_CREAT | O_EXCL | O_NOFOLLOW`.
    func openLogFile() {
        _ = openFreshLogFile(in: logDirectory, baseName: "thaw_\(Self.fileNameStyle.format(Date()))")
    }

    @discardableResult
    package func openFreshLogFile(in directory: URL, baseName: String) -> URL? {
        guard let created = Self.createExclusiveLogFile(in: directory, baseName: baseName) else {
            osLog.error("Failed to create diagnostic log file exclusively")
            enabled.store(false, ordering: .releasing)
            return nil
        }
        enabled.store(true, ordering: .releasing)
        activateOpenedLogFile(fd: created.fd, fileURL: created.fileURL, initialSize: 0, directory: directory)
        return created.fileURL
    }

    private func activateOpenedLogFile(fd: Int32, fileURL: URL, initialSize: UInt64, directory: URL) {
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        fileHandleLock.withLock { $0 = handle }
        currentLogFileLock.withLock { $0 = fileURL }
        segmentOpenedAtLock.withLock { $0 = Date() }

        let version = Bundle.main.versionString ?? "unknown"
        let build = Bundle.main.buildString ?? "unknown"
        let sha = Bundle.main.infoDictionary?["GitCommitSHA"] as? String ?? "unknown"
        let header = """
        ========================================
        Rebrab Diagnostic Log
        Started: \(Self.timestampStyle.format(Date()))
        Process: \(ProcessInfo.processInfo.processName)
        Version: \(version) (\(build)) commit \(sha)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        ========================================\n\n
        """
        var headerBytes: UInt64 = 0
        if let data = header.data(using: .utf8) {
            handle.write(data)
            headerBytes = UInt64(data.count)
        }
        let totalSize = initialSize + headerBytes
        fileSizeLock.withLock { $0 = FileSizeCount(bytes: totalSize) }

        osLog.info("Diagnostic logging started")

        pruneOldLogFiles(in: directory)
    }

    func closeLogFile() {
        fileHandleLock.withLock { handle in
            if let handle {
                let ts = Self.timestampStyle.format(Date())
                let footer = "\n\(ts) [DiagnosticLogger] Diagnostic logging stopped\n"
                if let data = footer.data(using: .utf8) {
                    handle.write(data)
                }
                try? handle.close()
            }
            handle = nil
        }
        currentLogFileLock.withLock { $0 = nil }
        osLog.info("Diagnostic logging stopped")
    }

    // MARK: - Logging

    /// Log levels matching OSLog conventions.
    public enum Level: String {
        case debug = "DEBUG"
        case info = "INFO"
        case notice = "NOTICE"
        case warning = "WARNING"
        case error = "ERROR"
    }

    /// Writes a log message to the diagnostic log file.
    ///
    /// This is a no-op when diagnostic logging is disabled.
    ///
    /// - Parameters:
    ///   - level: The severity level.
    ///   - category: The logger category (e.g. "MenuBarItemManager").
    ///   - message: The log message.
    func log(level: Level, category: String, message: String) {
        guard isEnabled else { return }

        let timestamp = Self.timestampStyle.format(Date())
        let line = Self.record(timestamp: timestamp, level: level, category: category, message: message)

        guard let data = line.data(using: .utf8) else { return }

        writeQueue.async { [weak self] in
            self?.fileHandleLock.withLock { handle in
                handle?.write(data)
            }
            self?.rotateIfNeeded(afterWriting: UInt64(data.count))
        }
    }

    /// Stable domain and numeric code for logging an error without exposing paths, URLs, or descriptions.
    public static func errorCode(_ error: any Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain)#\(nsError.code)"
    }

    /// One file record. Line breaks inside the text are escaped, so a message can't
    /// forge a separate record, such as a path read from an imported profile.
    static func record(timestamp: String, level: Level, category: String, message: String) -> String {
        "\(timestamp) [\(level.rawValue)] [\(escapingLineBreaks(category))] \(escapingLineBreaks(message))\n"
    }

    static func escapingLineBreaks(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        var escaped = ""
        escaped.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\r\n": escaped += "\\r\\n"
            case _ where character.isNewline:
                for scalar in character.unicodeScalars {
                    escaped += "\\u{\(String(scalar.value, radix: 16))}"
                }
            default: escaped.append(character)
            }
        }
        return escaped
    }
}

// MARK: - DiagLog

/// A lightweight diagnostic-aware logger that wraps os.Logger and
/// additionally writes to the diagnostic log file when enabled. Create one
/// per component, for example DiagLog(category: "MenuBarItemManager") then
/// log.debug("something happened").
///
/// Only the optional local file gets the full text by default. Messages can
/// contain app names, item titles and paths, even when file logging is off.
/// Keep their contents private in the unified log at every level.
///
/// Every level gates on its listeners before evaluating the message: the
/// autoclosure stays un-evaluated unless the diagnostic file is open or
/// os_log will actually persist that level. Debug and info are not persisted
/// in a normal session, so debug call sites inside per-item loops cost one
/// flag check and build no string.
public struct DiagLog: Sendable {
    private let osLogger: Logger
    private let category: String

    public init(category: String) {
        self.osLogger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab",
            category: category
        )
        self.category = category
    }

    public func debug(_ message: @autoclosure () -> String) {
        guard DiagnosticLogger.shared.isEnabled || osLogger.isEnabled(type: .debug) else { return }
        let msg = message()
        osLogger.debug("\(msg, privacy: .private)")
        DiagnosticLogger.shared.log(level: .debug, category: category, message: msg)
    }

    public func info(_ message: @autoclosure () -> String) {
        guard DiagnosticLogger.shared.isEnabled || osLogger.isEnabled(type: .info) else { return }
        let msg = message()
        osLogger.info("\(msg, privacy: .private)")
        DiagnosticLogger.shared.log(level: .info, category: category, message: msg)
    }

    public func notice(_ message: @autoclosure () -> String) {
        // OSLogType has no notice level; .default is the nearest gate and is
        // always persisted, so the file flag is the meaningful one here.
        guard DiagnosticLogger.shared.isEnabled || osLogger.isEnabled(type: .default) else { return }
        let msg = message()
        osLogger.notice("\(msg, privacy: .private)")
        DiagnosticLogger.shared.log(level: .notice, category: category, message: msg)
    }

    public func warning(_ message: @autoclosure () -> String) {
        // OSLogType has no warning level; os.Logger's warning maps onto the
        // error level.
        guard DiagnosticLogger.shared.isEnabled || osLogger.isEnabled(type: .error) else { return }
        let msg = message()
        osLogger.warning("\(msg, privacy: .private)")
        DiagnosticLogger.shared.log(level: .warning, category: category, message: msg)
    }

    public func error(_ message: @autoclosure () -> String) {
        guard DiagnosticLogger.shared.isEnabled || osLogger.isEnabled(type: .error) else { return }
        let msg = message()
        osLogger.error("\(msg, privacy: .private)")
        DiagnosticLogger.shared.log(level: .error, category: category, message: msg)
    }
}
