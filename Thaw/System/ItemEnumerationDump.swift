//
//  ItemEnumerationDump.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel
import ThawAXCore

/// Diagnose stable item keys by recording raw AXExtrasMenuBar identity attributes in local JSON; no network upload.
/// rebrab://dump-items?callback=<url> writes to ~/Library/Logs/Thaw/ and returns only a path and per-app summary
/// to a callback the approved sender itself handles.
enum ItemEnumerationDump {
    private static let diagLog = DiagLog(category: "ItemEnumerationDump")

    /// Include first-level children because some apps publish identity on an inner button, not the container.
    struct DumpedItem: Codable {
        let index: Int
        let occurrence: Int
        let role: String?
        let title: String?
        let identifier: String?
        let description: String?
        let help: String?
        let valueDescription: String?
        let stringValue: String?
        let frameX: Double
        let frameY: Double
        let frameWidth: Double
        let frameHeight: Double
        let childCount: Int
        /// Child identity attributes for containers that publish none.
        let innerAttributes: [Inner]?

        struct Inner: Codable {
            let role: String?
            let title: String?
            let identifier: String?
            let description: String?
            let help: String?
        }
    }

    struct DumpedApp: Codable {
        let bundleIdentifier: String
        let processIdentifier: Int
        let items: [DumpedItem]
    }

    struct Report: Codable {
        let timestamp: String
        let apps: [DumpedApp]
        let discovery: [DiscoveryResult]?
        /// Where MenuBarAgent draws the items, one entry per bar. Nil when it could not be read,
        /// and in reports written before this was recorded.
        let drawnBars: [DrawnBar]?
    }

    struct DiscoveryResult: Codable {
        let bundleIdentifier: String
        let processIdentifier: Int
        let result: String
    }

    @discardableResult
    static func run(
        in directory: URL = DiagnosticLogger.shared.logDirectory,
        now: Date = Date(),
        retentionDays: Int = DiagnosticLogger.itemDumpRetentionDays,
        maxCount: Int = DiagnosticLogger.itemDumpMaxCount
    ) -> URL? {
        writeReport(collectReport(), in: directory, now: now, retentionDays: retentionDays, maxCount: maxCount)
    }

    /// Collects the report and atomically writes it straight to `destination`, leaving no copy in the log folder.
    static func run(writingTo destination: URL) throws {
        try writeReport(collectReport(), to: destination)
    }

    static func collectReport(now: Date = Date()) -> Report {
        var dumpedApps: [DumpedApp] = []
        var discovery: [DiscoveryResult] = []
        for runningApp in NSWorkspace.shared.runningApplications {
            if let app = collectApp(for: runningApp, discovery: &discovery) {
                dumpedApps.append(app)
            }
        }
        return Report(
            timestamp: ISO8601DateFormatter().string(from: now),
            apps: dumpedApps,
            discovery: discovery,
            drawnBars: readDrawnBars()
        )
    }

    private static func collectApp(for runningApp: NSRunningApplication, discovery: inout [DiscoveryResult]) -> DumpedApp? {
        var result = "application wrapper unavailable; terminated=\(runningApp.isTerminated)"
        defer {
            discovery.append(DiscoveryResult(
                bundleIdentifier: runningApp.bundleIdentifier ?? "(unknown)",
                processIdentifier: Int(runningApp.processIdentifier),
                result: result
            ))
        }
        guard let app = AXHelpers.application(for: runningApp) else { return nil }
        result = "extras menu bar absent or unreadable"
        guard let bar = AXHelpers.extrasMenuBar(for: app) else { return nil }
        guard let children = AXHelpers.childrenIfAvailable(for: bar) else {
            result = "extras menu bar children unreadable"
            return nil
        }
        result = "extras menu bar children=\(children.count)"
        guard !children.isEmpty else { return nil }

        // Match production's per-app screen-x occurrence order; read each frame only once.
        let frames = children.map { AXHelpers.frame(for: $0) }
        let xOrder = children.indices.sorted { lhs, rhs in
            (frames[lhs]?.minX ?? .infinity) < (frames[rhs]?.minX ?? .infinity)
        }
        let items = xOrder.enumerated().map { occurrence, childIndex in
            collectItem(child: children[childIndex], childIndex: childIndex, occurrence: occurrence, frame: frames[childIndex] ?? .zero)
        }
        return DumpedApp(
            bundleIdentifier: runningApp.bundleIdentifier ?? "(pid \(runningApp.processIdentifier))",
            processIdentifier: Int(runningApp.processIdentifier),
            items: items
        )
    }

    private static func collectItem(child: AXElement, childIndex: Int, occurrence: Int, frame: CGRect) -> DumpedItem {
        let innerChildren = AXHelpers.children(for: child)
        let inner = innerChildren.map { element in
            let attributes = AXHelpers.descendantAttributes(for: element)
            return DumpedItem.Inner(
                role: attributes.role,
                title: attributes.title?.trimmed,
                identifier: attributes.identifier?.trimmed,
                description: attributes.accessibilityDescription?.trimmed,
                help: AXHelpers.help(for: element)?.trimmed
            )
        }
        return DumpedItem(
            index: childIndex,
            occurrence: occurrence,
            role: AXHelpers.roleString(for: child),
            title: AXHelpers.title(for: child)?.trimmed,
            identifier: AXHelpers.identifier(for: child)?.trimmed,
            description: AXHelpers.description(for: child)?.trimmed,
            help: AXHelpers.help(for: child)?.trimmed,
            valueDescription: AXHelpers.valueDescription(for: child)?.trimmed,
            stringValue: AXHelpers.stringValue(for: child)?.trimmed,
            frameX: frame.minX,
            frameY: frame.minY,
            frameWidth: frame.width,
            frameHeight: frame.height,
            childCount: innerChildren.count,
            innerAttributes: inner.isEmpty ? nil : inner
        )
    }

    static func encodeReport(_ report: Report) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(report)
    }

    /// Writes `report` into `directory` as an `item-dump-*.json`, then prunes older dumps while keeping this file intact.
    @discardableResult
    static func writeReport(
        _ report: Report,
        in directory: URL = DiagnosticLogger.shared.logDirectory,
        now: Date = Date(),
        retentionDays: Int = DiagnosticLogger.itemDumpRetentionDays,
        maxCount: Int = DiagnosticLogger.itemDumpMaxCount
    ) -> URL? {
        guard let data = encodeReport(report) else {
            diagLog.error("dump: failed to encode report")
            return nil
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            diagLog.error("dump: cannot create directory: \(DiagnosticLogger.errorCode(error))")
            return nil
        }

        let fileURL = DiagnosticLogger.uniqueItemDumpURL(in: directory, timestamp: Int(now.timeIntervalSince1970)) {
            FileManager.default.fileExists(atPath: $0.path)
        }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            diagLog.error("dump: write failed: \(DiagnosticLogger.errorCode(error))")
            return nil
        }

        DiagnosticLogger.pruneItemDumps(
            in: directory,
            retentionDays: retentionDays,
            maxCount: maxCount,
            now: now,
            protected: [fileURL]
        )

        let totalItemCount = report.apps.reduce(0) { $0 + $1.items.count }
        diagLog.info("dump: \(totalItemCount) item(s) across \(report.apps.count) app(s)")
        return fileURL
    }

    /// Atomically writes `report` directly to an explicit export destination without touching the log folder.
    static func writeReport(_ report: Report, to destination: URL) throws {
        guard let data = encodeReport(report) else {
            diagLog.error("dump: failed to encode report")
            throw CocoaError(.fileWriteUnknown)
        }
        try MaintenanceTools.atomicallyReplaceItem(at: destination) { temporaryFile in
            try data.write(to: temporaryFile, options: .atomic)
        }
        let totalItemCount = report.apps.reduce(0) { $0 + $1.items.count }
        diagLog.info("dump: exported \(totalItemCount) item(s) across \(report.apps.count) app(s)")
    }

    /// Sends the dump's path and summary to a callback that deliverableCallback accepted, with the app it
    /// confirmed, in the background as every callback goes. Tests pass the launch.
    static func respond(
        fileURL: URL,
        callback: URLComponents,
        app: URL,
        launch: (URL, URL?, NSWorkspace.OpenConfiguration) -> Bool = CallbackRecipient.launch(_:with:configuration:)
    ) {
        guard let url = callbackURL(callback, fileURL: fileURL, apps: readApps(from: fileURL)) else {
            diagLog.warning("dump: failed to compose callback URL")
            return
        }
        _ = launch(url, app, CallbackRecipient.replyConfiguration())
    }

    private static func readApps(from fileURL: URL) -> [DumpedApp] {
        guard let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        return (try? JSONDecoder().decode(Report.self, from: data))?.apps ?? []
    }
}

private extension String {
    /// Cap long live metric strings for readable dumps and short callback URLs.
    var trimmed: String {
        String(prefix(200))
    }
}
