//
//  PublicLogPrivacySourceScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//

import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
import ThawModuleKit
@testable import Thaw

/// Guards public unified-log privacy repo-wide with a strict allowlist scanner and shrinking baseline
/// (`.public-log-privacy.baseline`), plus targeted unit tests for redaction helpers (wringer 01#4, 03#5, 03#9).
@Suite("Public log privacy and source scan")
struct PublicLogPrivacySourceScanTests {
    /// Clean files audited by W-LOGS: must have zero public-log violations and must never appear in the baseline.
    static let cleanAuditedFiles: [String] = [
        "packages/MenuBarModel/Sources/MenuBarModel/DiagnosticLogger.swift",
        "packages/MenuBarModel/Sources/MenuBarModel/DiagnosticLogger+Rotation.swift",
        "Thaw/MenuBar/Control/RebrabSectionController.swift",
        "Thaw/MenuBar/Control/RebrabSectionController+StandInMerge.swift",
        "Thaw/MenuBar/Control/RebrabSectionController+UntitledKeyDrift.swift",
        "Thaw/MenuBar/Control/MechanismPositionStore.swift",
        "Thaw/MenuBar/Control/MechanismPositionStore+Cluster.swift",
        "Thaw/MenuBar/Control/MechanismPositionStore+Logging.swift",
        "Thaw/MenuBar/Control/MechanismPositionStore+Overflow.swift",
        "Thaw/MenuBar/Control/MechanismPositionStore+Refusals.swift",
        "Thaw/MenuBar/Control/MechanismPositionStore+Identity.swift",
        "Thaw/MenuBar/Control/OverflowOrderPolicy.swift",
        "Thaw/MenuBar/Control/DriftCorrection+Look.swift",
        "Thaw/MenuBar/Control/StandardAllowListHider+Diagnostics.swift",
        "Thaw/Items/Capture/CaptureDiagnostics.swift",
        "Thaw/Items/Capture/CaptureDiagnostics+Stored.swift",
        "Thaw/Items/Manager/MenuBarItemManager+OrderConfirmation.swift",
        "Thaw/Items/Manager/MenuBarItemManager+AbsentAppSiblings.swift",
        "Thaw/App/AppDelegate.swift",
        "Thaw/App/AppDelegate+AppRoutes.swift",
        "Thaw/App/AppDelegate+ModuleHolds.swift",
        "Thaw/App/AppDelegate+ProxyPress.swift",
        "Thaw/System/SettingsURIHandler.swift",
        "Thaw/System/SettingsURIHandler+Consent.swift",
        "Thaw/System/SettingsURIHandler+Logging.swift",
        "Thaw/System/SettingsURIHandler+Appearance.swift",
        "Thaw/System/SettingsURIHandler+ApprovalDialog.swift",
        "Thaw/System/SettingsURIHandler+Launcher.swift",
        "Thaw/System/SettingsURIDeputy.swift",
        "Thaw/System/ReducedMode/ReducedModeController.swift",
        "Thaw/System/ReducedMode/ReducedModeURLCommand.swift",
        "Thaw/System/ItemEnumerationDump.swift",
        "Thaw/System/MaintenanceTools+Diagnostics.swift",
        "Thaw/Settings/Models/Preferences/ToolsSettings.swift",
        "Thaw/Settings/SettingsPanes/Tools/DiagnosticFilesSection+Actions.swift",
        // #422 moved and rewrote the module host's log lines into these files; all name a module by token.
        "Thaw/Modules/ModuleHost.swift",
        "Thaw/Modules/ModuleHost+Launch.swift",
        "Thaw/Modules/ModuleHost+LaunchVerification.swift",
        "Thaw/Modules/ModuleHost+Logging.swift",
        "Thaw/Modules/ModuleHost+ProcessVerification.swift",
        "Thaw/Modules/ModuleHost+Reopen.swift",
        "Thaw/Modules/ModuleHost+Shutdown.swift",
        "Thaw/Modules/ModuleHost+Stopping.swift",
    ]

    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func readSource(_ relativePath: String) throws -> String {
        let url = repositoryRoot.appendingPathComponent(relativePath)
        try #require(FileManager.default.fileExists(atPath: url.path), "\(relativePath) is missing")
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "\(relativePath) is empty")
        return source
    }

    /// Exact count of entries allowed in `.public-log-privacy.baseline`.
    /// Must only ratchet downward: growing the baseline requires a visible edit to this constant.
    static let expectedBaselineEntryCount = 1137

    private static func loadBaseline() throws -> [String: [String]] {
        let url = repositoryRoot.appendingPathComponent(".public-log-privacy.baseline")
        try #require(FileManager.default.fileExists(atPath: url.path), ".public-log-privacy.baseline is missing")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([String: [String]].self, from: data)
    }

    // MARK: - Repository-wide allowlist scan with shrinking per-entry baseline

    @Test("Repo-wide allowlist scan catches every new violation, rejects unbalanced calls, and enforces a per-entry shrinking baseline")
    func repositoryMatchesShrinkingPrivacyBaseline() throws {
        let baseline = try Self.loadBaseline()
        let totalBaselineEntries = baseline.values.reduce(0) { $0 + $1.count }
        #expect(
            totalBaselineEntries == Self.expectedBaselineEntryCount,
            "Baseline entry count (\(totalBaselineEntries)) does not match expectedBaselineEntryCount (\(Self.expectedBaselineEntryCount)); shrink the constant when fixing leaks, never grow it"
        )

        let files = try PublicLogPrivacyScanner.repositorySourceFiles(in: Self.repositoryRoot)
        #expect(files.count >= 1000, "Expected to discover >= 1000 source files across Thaw/ and packages/*/Sources, saw \(files.count)")

        var totalCalls = 0
        var actualEntries: [String: [String]] = [:]
        var unbalancedCalls: [PublicLogPrivacyViolation] = []

        for rel in files {
            let source = try Self.readSource(rel)
            let result = PublicLogPrivacyScanner.scan(source: source, file: rel)
            totalCalls += result.callCount

            let unbalanced = result.violations.filter { $0.kind == .unbalancedCall }
            unbalancedCalls.append(contentsOf: unbalanced)

            if !result.violations.isEmpty {
                actualEntries[rel] = result.violations.map(\.baselineEntryKey).sorted()
            }
        }

        let diff = PublicLogPrivacyScanner.compareBaseline(baseline: baseline, actual: actualEntries)
        #expect(totalCalls >= 1390, "Expected to inspect >= 1390 log calls repo-wide, saw \(totalCalls)")
        #expect(unbalancedCalls.isEmpty, "Unbalanced log calls must never be dropped unscanned:\n\(unbalancedCalls.map(\.description).joined(separator: "\n"))")
        #expect(diff.regressions.isEmpty, "New public-log privacy violations detected:\n\(diff.regressions.prefix(20).joined(separator: "\n"))")
        #expect(diff.staleEntries.isEmpty, "Baseline entries can be shrunk or removed:\n\(diff.staleEntries.prefix(20).joined(separator: "\n"))")
    }

    @Test("Per-entry baseline catches fixing one leak while adding a new leak in the same file")
    func baselineComparisonCatchesSameFileLeakSwap() {
        let before = #"diagLog.error("failed: \(error)")"#
        let after = #"diagLog.info("patched \(key)")"#
        let beforeScan = PublicLogPrivacyScanner.scan(source: before, file: "Thaw/Sample.swift")
        let afterScan = PublicLogPrivacyScanner.scan(source: after, file: "Thaw/Sample.swift")
        #expect(beforeScan.violations.count == 1)
        #expect(afterScan.violations.count == 1)

        let baseline = ["Thaw/Sample.swift": beforeScan.violations.map(\.baselineEntryKey)]
        let actual = ["Thaw/Sample.swift": afterScan.violations.map(\.baselineEntryKey)]
        let diff = PublicLogPrivacyScanner.compareBaseline(baseline: baseline, actual: actual)
        #expect(diff.regressions.count == 1, "a new leak in the same file must fail even when total file count is unchanged")
        #expect(diff.staleEntries.count == 1, "the resolved baseline entry must also be flagged for removal")
    }

    @Test("All audited W-LOGS files stay clean and out of the baseline")
    func auditedFilesHaveZeroPrivateDataInPublicLogs() throws {
        let baseline = try Self.loadBaseline()
        var totalCalls = 0
        for file in Self.cleanAuditedFiles {
            #expect(baseline[file] == nil, "\(file) is audited clean and must not be baselined")
            let source = try Self.readSource(file)
            let result = PublicLogPrivacyScanner.scan(source: source, file: file)
            totalCalls += result.callCount
            #expect(result.violations.isEmpty, "Public-log privacy violations in \(file): \(result.violations.map(\.description))")
        }
        #expect(totalCalls >= 80, "Expected to inspect at least 80 log calls across clean audited files, saw \(totalCalls)")

        // AppDelegate+Quit.swift carries only the pre-existing QuitRequestSource.current() line, which #422 moved there
        // from AppDelegate.swift; AppDelegate.swift's URI and focus-trace lines are audited clean above.
        let quitFile = "Thaw/App/AppDelegate+Quit.swift"
        let quitScan = PublicLogPrivacyScanner.scan(source: try Self.readSource(quitFile), file: quitFile)
        #expect(quitScan.violations.count == 1, "Unexpected violations in AppDelegate+Quit.swift: \(quitScan.violations.map(\.description))")
        #expect(quitScan.violations.first?.detail == #"\(QuitRequestSource.current())"#)
        #expect(baseline[quitFile]?.count == 1, "AppDelegate+Quit.swift's one baseline entry is the QuitRequestSource line")
    }

    @Test("Every diagnostic level keeps the message private in the unified log")
    func privateMessageForwarding() throws {
        let source = try Self.readSource("packages/MenuBarModel/Sources/MenuBarModel/DiagnosticLogger.swift")
        for level in ["debug", "info", "notice", "warning", "error"] {
            #expect(source.contains(#"osLogger.\#(level)("\(msg, privacy: .private)")"#))
        }
    }

    @Test("Capture diagnostic summaries describe the source and glyph without echoing free text")
    func captureSummaryHasOnlyTypedValues() {
        let known = CaptureDiagnostics.CropSummary(source: .displayStrip, presence: .present)
        #expect(known.logToken == "source=display-strip presence=present")
        let other = CaptureDiagnostics.CropSummary(source: .init(rawValue: "/Users/example/Secret"), presence: .indeterminate)
        #expect(other.logToken == "source=unknown presence=indeterminate")
    }

    // MARK: - B1 & S2 targeted structural guards

    @Test("MechanismPositionStore write labels use typed WriteOperation and never embed item keys")
    func positionStoreWriteLabelsCarryNoKeys() throws {
        // The write itself lives in OrderTableWriter.swift since PRF-019 (#413).
        let storeSource = try Self.readSource("Thaw/MenuBar/Control/MechanismPositionStore.swift")
            + Self.readSource("Thaw/MenuBar/Control/OrderTableWriter.swift")
        #expect(storeSource.contains("func write(\n        _ what: WriteOperation,"))
        #expect(!storeSource.contains("_ what: String"))
        #expect(!storeSource.contains(#"write("move \(key)"#))
        #expect(!storeSource.contains("outcome.changes.map(\\.description)"))
        #expect(!storeSource.contains("refused.sorted()"))

        let clusterSource = try Self.readSource("Thaw/MenuBar/Control/MechanismPositionStore+Cluster.swift")
        #expect(clusterSource.contains(".moveCluster(count:"))
        #expect(!clusterSource.contains("cluster.map"))
        #expect(!clusterSource.contains(#"\(anchor)"#))
        #expect(!clusterSource.contains(#"\.rawValue"#))

        let deputySource = try Self.readSource("Thaw/System/SettingsURIDeputy.swift")
        #expect(!deputySource.contains("sender.bundleIdentifier"))
    }

    // MARK: - Scanner negative and positive controls

    @Test("Allowlist scanner catches all 18 bypass samples plus unbalanced calls and original leaking controls")
    func scannerCatchesAllLeakingSamples() {
        let leakingSamples: [(label: String, source: String)] = [
            // All 18 review bypass samples:
            ("bare url", #"diagLog.warning("bad: \(url)")"#),
            ("item.title", #"diagLog.info("item: \(item.title)")"#),
            ("item.canonicalIdentifier", #"diagLog.info("item: \(item.canonicalIdentifier)")"#),
            ("app.localizedName", #"diagLog.info("app: \(app.localizedName)")"#),
            ("items", #"diagLog.info("items: \(items)")"#),
            ("keys.sorted", #"diagLog.info("keys: \(keys.sorted())")"#),
            ("item.description", #"diagLog.info("item: \(item.description)")"#),
            ("err", #"diagLog.error("failed: \(err)")"#),
            ("String(describing: error)", #"diagLog.error("failed: \(String(describing: error))")"#),
            ("String(describing: url)", #"diagLog.warning("bad: \(String(describing: url))")"#),
            ("error.userInfo", #"diagLog.error("info: \(error.userInfo)")"#),
            ("renamed local", #"let names = plan.hiddenApps.sorted(); diagLog.info("hiding \(names)")"#),
            ("string concatenation", #"diagLog.info("hiding " + names)"#),
            ("prebuilt message", #"diagLog.info(msg)"#),
            ("driftLog receiver", #"driftLog.info("app: \(bundle)")"#),
            ("overflowLog receiver", #"overflowLog.info("key: \(key)")"#),
            ("jobLog receiver", #"jobLog.info("job: \(name)")"#),
            ("logger receiver", #"logger.info("item: \(item.logString)")"#),
            ("substring allowlist bypass", #"diagLog.error("oops: \(item.logString + errorCode(e))")"#),
            ("unbalanced paren inside literal", #"diagLog.info("unclosed ( here: \(secret)")"#),
            // Additional guards (B1 cluster/key rawValue, fault level, original 12 controls):
            ("cluster rawValue", #"diagLog.info("move \(cluster.map(\.rawValue))")"#),
            ("key rawValue", #"diagLog.info("move \(key.rawValue)")"#),
            ("fault level", #"diagLog.fault("leaked \(bundleID)")"#),
            ("hiddenApps.sorted", #"diagLog.info("hiding \(plan.hiddenApps.sorted())")"#),
            ("url.absoluteString", #"diagLog.warning("bad url: \(url.absoluteString)")"#),
            ("callback", #"diagLog.error("bad callback: \(callback)")"#),
            ("item.logString", #"diagLog.info("\(item.logString) not moved")"#),
            ("fileURL.path", #"diagLog.info("wrote \(fileURL.path)")"#),
            ("error.localizedDescription", #"diagLog.error("failed: \(error.localizedDescription)")"#),
            ("raw error", #"diagLog.warning("failed: \(error)")"#),
            ("sender.bundleIdentifier", #"diagLog.info("from \(sender.bundleIdentifier)")"#),
            ("command.itemIDs", #"diagLog.info("move \(command?.itemIDs ?? [])")"#),
            ("osLog public url", #"osLog.warning("reduced: \(url.absoluteString, privacy: .public)")"#),
            ("osLog public path", #"osLog.info("started: \(fileURL.path, privacy: .public)")"#),
            ("osLog public apps", #"osLog.info("apps: \(hidden.sorted().joined(separator: ", "), privacy: .public)")"#),
            // Inline DiagLog(category:), optional-chained receivers, and message-forwarding closures:
            ("inline DiagLog leak", #"DiagLog(category: "CaptureDiagnostics").info("[CapturePixelTrace] stored item=\(item.uniqueIdentifier) raw=\(url.path)")"#),
            ("inline DiagLog error", #"DiagLog(category: "OwnerHealth").error("failed: \(error)")"#),
            ("optional-chained receiver", #"diagLog?.debug("item=\(item.title)")"#),
            ("inline DiagLog forwarding closure", #"var sink: (String) -> Void = { DiagLog(category: "PerAppFallback").warning("\($0)") }"#),
            ("shorthand forwarding closure", #"let forward: (String) -> Void = { diagLog.warning($0) }"#),
            ("named forwarding closure", #"let forward: (String) -> Void = { msg in diagLog.info(msg) }"#),
            ("optional forwarding closure", #"let forward: (String) -> Void = { diagLog?.error("\($0)") }"#),
            // Module host lines as #422 wrote them:
            ("module bundle name", #"Self.diagLog.info("Module \(instance.canonicalURL.lastPathComponent) exited before launch completed")"#),
            ("module verdict description", #"Self.diagLog.info("Module not launched: \(String(describing: bundle.verdict))")"#),
            ("module identifier", #"Self.diagLog.error("Module \(identifier) keeps quitting; not restarting it")"#),
            ("verification reason", #"Self.diagLog.error("Module failed post-launch verification: \(reason)")"#),
        ]

        for sample in leakingSamples {
            let result = PublicLogPrivacyScanner.scan(source: sample.source, file: sample.label)
            #expect(!result.violations.isEmpty, "Scanner missed leaking sample [\(sample.label)]: \(sample.source)")
        }

        // An actually unbalanced call in code fails loudly as `.unbalancedCall` naming file and line.
        let brokenSource = "\n\ndiagLog.info(\"broken\" + (foo\n"
        let brokenResult = PublicLogPrivacyScanner.scan(source: brokenSource, file: "Broken.swift")
        #expect(brokenResult.violations.count == 1)
        #expect(brokenResult.violations.first?.kind == .unbalancedCall)
        #expect(brokenResult.violations.first?.file == "Broken.swift")
        #expect(brokenResult.violations.first?.line == 3)
    }

    @Test("Allowlist scanner accepts counts, Bools, numbers, safe enum rawValues, literal ternaries, and audited helpers")
    func scannerAcceptsSafePublicLogs() {
        let safeSamples: [String] = [
            #"diagLog.info("plan: hiding \(plan.hiddenApps.count) app(s)")"#,
            #"diagLog.info("moved \(apps.count - hiddenCount) item(s)")"#,
            #"diagLog.warning("Settings URI: route=\(request.route.logToken) reason=unrecognized")"#,
            #"diagLog.error("dump: write failed: \(DiagnosticLogger.errorCode(error))")"#,
            #"diagLog.info(Self.planLogSummary(revealed: revealedSection, plan: plan))"#,
            #"diagLog.info(Self.writeSummary(what, writtenCount: outcome.changes.count))"#,
            #"diagLog.info("outcome=\(pressed ? "pressed" : "not-pressed") access=\(route.access.rawValue)")"#,
            #"diagLog.info("Not confirming the \(section.logString) order: missed \(missed.count)")"#,
            #"osLog.warning("reduced mode: route=\(ReducedModeURLCommand.logToken(for: url), privacy: .public) reason=unrecognized")"#,
            #"osLog.info("reduced mode: hiding \(hidden.count) app(s) private=\(secret)")"#,
            #"DiagLog(category: "CaptureDiagnostics").info("[CapturePixelTrace] stored slot=\(Int(slot)) size=\(Int(image.width))x\(Int(image.height))")"#,
            #"diagLog?.info("count=\(items.count)")"#,
            #"Self.diagLog.info("Module \(Self.moduleLogToken(identifier)) running as pid \(Int(instance.identity.pid))")"#,
            #"Self.diagLog.info("Module \(Self.moduleLogToken(identifier)) not launched: \(bundle.verdict.logToken)")"#,
            #"Self.diagLog.error("Module \(Self.moduleLogToken(identifier)) failed post-launch verification: \(Self.verificationRefusalLogToken(reason))")"#,
            #"Self.diagLog.warning("Module reopen Apple Event failed for pid \(Int(pid)): OSStatus \(Int(status))")"#,
        ]
        for sample in safeSamples {
            let result = PublicLogPrivacyScanner.scan(source: sample, file: "<safe>")
            #expect(result.violations.isEmpty, "Scanner falsely flagged safe log \(sample): \(result.violations.map(\.description))")
        }
    }

    // MARK: - Pure redaction behavior tests

    @Test("Section controller plan log summary reports counts and state without bundle IDs or item keys")
    func sectionPlanLogSummaryOmitsBundleIDs() {
        let plan = HidingPlan(
            hiddenApps: ["com.example.secret.one", "com.example.secret.two"],
            concealedIdentifiers: ["com.example.secret.one:PrivateTitle", "com.example.secret.two:Item-0"],
            shownApps: ["com.example.visible"]
        )
        let summary = RebrabSectionController.planLogSummary(revealed: nil, plan: plan)
        #expect(summary.contains("nothing revealed"))
        #expect(summary.contains("hiding 2 app(s)"))
        #expect(summary.contains("showing 1 app(s)"))
        #expect(summary.contains("concealing 2 item(s)"))
        #expect(!summary.contains("com.example.secret"))
        #expect(!summary.contains("PrivateTitle"))
    }

    @Test("Position store write operations, summaries, refusal tokens, and error codes omit keys and paths")
    func positionStoreSummariesOmitKeysAndDescriptions() {
        let moveLine = MechanismPositionStore.writeSummary(.move(.after), writtenCount: 3)
        #expect(moveLine == "move after anchor: wrote 3 key(s)")

        let clusterAfter = MechanismPositionStore.writeSummary(.moveCluster(count: 2, rightward: true), writtenCount: 2)
        #expect(clusterAfter == "move cluster 2 key(s) after anchor: wrote 2 key(s)")

        let clusterBefore = MechanismPositionStore.writeSummary(.moveCluster(count: 4, rightward: false), writtenCount: 4)
        #expect(clusterBefore == "move cluster 4 key(s) before anchor: wrote 4 key(s)")

        let keptLine = MechanismPositionStore.removedKeptSummary(keptCount: 2)
        #expect(keptLine.contains("kept 2 key(s)"))

        #expect(MechanismPositionStore.unnamedRefusalLogToken(.countMismatch(drawn: 2, keys: 3)) == "count-mismatch(2/3)")
        #expect(MechanismPositionStore.unnamedRefusalLogToken(.sharedLocation) == "shared-location")

        let fixedKeyError = MechanismPositionStore.RespacesFixedKey(keys: [ItemKey("status:com.example.secret::PrivateItem")])
        let fixedSummary = MechanismPositionStore.errorSummary(fixedKeyError)
        #expect(fixedSummary == "fixed-key-respaced")
        #expect(!fixedSummary.contains("com.example.secret"))
        #expect(!fixedSummary.contains("PrivateItem"))

        let nsError = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoPermissionError,
            userInfo: [NSLocalizedDescriptionKey: "Cannot read /Users/example/secret.plist"]
        )
        let nsSummary = MechanismPositionStore.errorSummary(nsError)
        #expect(nsSummary == "\(NSCocoaErrorDomain)#\(NSFileReadNoPermissionError)")
        #expect(!nsSummary.contains("example"))
        #expect(!nsSummary.contains("secret.plist"))
    }

    @Test("Settings URI and Reduced Mode log tokens allowlist known routes, typed stop codes, and keys only")
    @MainActor
    func uriLogTokensAllowlistOnlyKnownValues() throws {
        let unrecognized = SettingsURIParser.parse(try #require(URL(string: "rebrab://secret-host?query=private&token=xyz")))
        #expect(unrecognized.route.logToken == "unknown")

        let malformed = SettingsURIRoute.malformed(host: "secret-host?token=xyz")
        #expect(malformed.logToken == "malformed")

        let search = SettingsURIParser.parse(try #require(URL(string: "rebrab://search?query=secret+term")))
        #expect(search.route.logToken == "search-prefilled")

        #expect(SettingsURIHandler.allowlistedKeyToken("not-a-real-key?token=1") == "unknown")
        #expect(SettingsURIHandler.allowlistedKeyToken("showIceIcon") == "showThawIcon")
        #expect(SettingsURIHandler.allowlistedGetKeyToken(nil) == "missing")
        #expect(SettingsURIHandler.allowlistedGetKeyToken("secret=123") == "unknown")
        #expect(SettingsURIHandler.allowlistedGetKeyToken("version") == "version")
        #expect(SettingsURIHandler.admissionStopLogCode(for: .stopped) == "stopped")
        #expect(SettingsURIHandler.admissionStopLogCode(for: .zenActive) == "zen-active")
        #expect(SettingsURIHandler.admissionStopLogCode(for: .notApproved) == "not-approved")
        #expect(SettingsURIHandler.admissionStopLogCode(for: .impersonatesRebrab) == "impersonates-rebrab")
        #expect(SettingsURIHandler.admissionStopLogCode(for: .menuBarAccessRefused) == "menu-bar-access-refused")
        #expect(SettingsURIHandler.admissionStopLogCode(for: .clearedWhileAsking) == "cleared-while-asking")
        #expect(SettingsURIHandler.gateRefusalLogToken(.impersonation) == "impersonation")
        #expect(SettingsURIHandler.gateRefusalLogToken(.dialogUp) == "dialog-up")
        #expect(SettingsURIHandler.gateRefusalLogToken(.notConsoleSession) == "not-console-session")

        let scope = SettingsURIHandler.PerDisplayScope.specificDisplay(uuid: "11111111-2222-3333-4444-555555555555")
        #expect(!scope.logDescription.contains("11111111"))

        let badReducedURL = try #require(URL(string: "rebrab://evil-host?bundle=com.example.secret&token=abc"))
        #expect(ReducedModeURLCommand.logToken(for: badReducedURL) == "unknown")
        let missingBundle = try #require(URL(string: "rebrab://hide-app?token=abc"))
        #expect(ReducedModeURLCommand.logToken(for: missingBundle) == "hide-app")
    }

    @Test("Module host log tokens name built-in modules, verdicts and refusals, and nothing else")
    func moduleHostLogTokensAllowlistOnlyKnownValues() {
        for module in ModuleIdentifier.allCases {
            #expect(ModuleHost.moduleLogToken(module.rawValue) == module.rawValue)
        }
        #expect(ModuleHost.moduleLogToken("com.example.secret.module") == "other")
        #expect(ModuleHost.moduleLogToken("/Users/example/Library/Modules/Secret.app") == "other")
        #expect(ModuleHost.moduleLogToken("") == "other")

        #expect(ModuleLaunchVerdict.launch.logToken == "launch")
        #expect(ModuleLaunchVerdict.notAModule.logToken == "not-a-module")
        #expect(ModuleLaunchVerdict.untrusted.logToken == "untrusted")
        #expect(ModuleLaunchVerdict.needsNewerThaw(requiredAPIVersion: 3).logToken == "needs-api-3")

        for reason in ["missing-executable-path", "executable-outside-bundle", "team-mismatch"] {
            #expect(ModuleHost.verificationRefusalLogToken(reason) == reason)
        }
        #expect(ModuleHost.verificationRefusalLogToken("its signature doesn't check out (-67050)") == "signature-refused(-67050)")
        #expect(ModuleHost.verificationRefusalLogToken("its signature names another identifier") == "signature-refused")
        let pathReason = ModuleHost.verificationRefusalLogToken("refused /Users/example/Secret.app (com.example.secret)")
        #expect(pathReason == "signature-refused")
    }
}
