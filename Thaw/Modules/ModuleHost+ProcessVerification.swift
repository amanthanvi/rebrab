//
//  ModuleHost+ProcessVerification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Carbon
import Darwin
import Security
import ThawModuleKit

extension ModuleHost {
    /// Raw kernel `KERN_PROC_PID` sample used to distinguish live processes, zombies, exited PIDs,
    /// and unreadable kernel errors without conflating failures with exits.
    nonisolated struct KernelProcQuery: Sendable {
        let returnCode: Int32
        let populatedBytes: Int
        let pid: pid_t
        let stat: Int32
        let flags: Int32
        let startTime: UInt64?
    }

    /// Converts a kernel `timeval` (`p_starttime`) to positive microseconds, treating `{0, 0}` or
    /// negative timestamps as unreadable (`nil`).
    static nonisolated func kernelStartTime(from start: timeval) -> UInt64? {
        guard start.tv_sec >= 0, start.tv_usec >= 0, start.tv_sec > 0 || start.tv_usec > 0 else {
            return nil
        }
        let sec = UInt64(start.tv_sec)
        let usec = UInt64(start.tv_usec)
        let (micros, overflow) = sec.multipliedReportingOverflow(by: 1_000_000)
        guard !overflow else { return nil }
        let (total, addOverflow) = micros.addingReportingOverflow(usec)
        return addOverflow ? nil : total
    }

    static nonisolated func queryKernelProc(pid: pid_t) -> KernelProcQuery {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let rc = mib.withUnsafeMutableBufferPointer { buffer in
            sysctl(buffer.baseAddress, 4, &info, &size, nil, 0)
        }
        guard rc == 0, size >= MemoryLayout<kinfo_proc>.size else {
            return KernelProcQuery(returnCode: rc, populatedBytes: size, pid: -1, stat: 0, flags: 0, startTime: nil)
        }
        let startMicros = kernelStartTime(from: info.kp_proc.p_starttime)
        return KernelProcQuery(
            returnCode: rc,
            populatedBytes: size,
            pid: info.kp_proc.p_pid,
            stat: Int32(info.kp_proc.p_stat),
            flags: info.kp_proc.p_flag,
            startTime: startMicros
        )
    }

    /// Resolves three-state ownership and positive kernel start time directly from the OS launch result.
    /// Ownership is `.positivelyAttributed` iff `createsNewInstance == true` AND `initialQuery` returns
    /// a complete matching `kinfo_proc` with a positive `startTime`; otherwise `.unknown`.
    static nonisolated func launchAttribution(
        createsNewInstance: Bool,
        pid: pid_t,
        initialQuery: KernelProcQuery?
    ) -> (startTime: UInt64?, ownership: LaunchOwnership) {
        guard pid > 0,
              let query = initialQuery,
              query.returnCode == 0,
              query.populatedBytes >= MemoryLayout<kinfo_proc>.size,
              query.pid == pid,
              let startTime = query.startTime,
              startTime > 0
        else {
            return (nil, .unknown)
        }
        return (startTime, createsNewInstance ? .positivelyAttributed : .unknown)
    }

    /// Three-state kernel liveness check.
    /// - `.exited`: PID no longer exists (`size == 0`), is a zombie (`SZOMB`), or start time changed (PID reused).
    /// - `.unknown`: `sysctl` failed, returned a short/mismatched record, or `expectedStartTime` / `query.startTime` is missing/zero.
    /// - `.alive`: PID exists, is non-zombie, and matches `expectedStartTime > 0`.
    static nonisolated func processLiveness(
        pid: pid_t,
        expectedStartTime: UInt64?,
        queryProc: @Sendable (pid_t) -> KernelProcQuery = queryKernelProc(pid:)
    ) -> ProcessLiveness {
        guard pid > 0 else { return .exited }
        let query = queryProc(pid)
        guard query.returnCode == 0 else { return .unknown }
        if query.populatedBytes == 0 { return .exited }
        guard query.populatedBytes >= MemoryLayout<kinfo_proc>.size, query.pid == pid else {
            return .unknown
        }
        if query.stat == SZOMB { return .exited }
        guard let expectedStartTime, expectedStartTime > 0,
              let observedStartTime = query.startTime, observedStartTime > 0
        else { return .unknown }
        return observedStartTime == expectedStartTime ? .alive : .exited
    }

    static nonisolated func liveExecutablePath(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)
    }

    static nonisolated func isExecutablePath(_ executablePath: String, insideCanonicalBundle canonicalBundle: URL) -> Bool {
        guard executablePath.hasPrefix("/") else { return false }
        let bundlePath = rawFilePath(of: canonicalBundle)
        let prefix = bundlePath + "/Contents/MacOS/"
        return executablePath.hasPrefix(prefix) && executablePath.count > prefix.count
    }

    private nonisolated struct LiveVerificationTarget: Sendable {
        let pid: pid_t
        let startTime: UInt64?
        let expectedCanonicalURL: URL
        let expectedBundleID: String
        let expectedTeamID: String
    }

    /// Validates a newly launched process off the main actor: confirms live kernel identity, verifies
    /// `proc_pidpath` inside the admitted canonical bundle, and validates the live code signature.
    /// Returns `.livenessUnknown` on unreadable liveness so the caller can poll within `callerDeadline` (Closure 8).
    static nonisolated func verifyLaunchedProcessLive(
        _ process: LaunchedProcess,
        expectedCanonicalURL: URL,
        expectedBundleID: String,
        expectedTeamID: String,
        checkProcessLiveness: @escaping @Sendable (pid_t, UInt64?) -> ProcessLiveness = { pid, startTime in
            processLiveness(pid: pid, expectedStartTime: startTime)
        },
        executablePathOfPID: @escaping @Sendable (pid_t) -> String? = liveExecutablePath(of:),
        codeCheck: @escaping @Sendable (pid_t, URL, String) -> AnchoredTeam.Check = { pid, url, bundleID in
            AnchoredTeam.ofProcess(pid, bundleURL: url, bundleIdentifier: bundleID)
        }
    ) async -> LaunchedProcessVerification {
        if let early = livenessPrecondition(await process.liveness()) { return early }
        let target = LiveVerificationTarget(
            pid: process.pid,
            startTime: process.startTime,
            expectedCanonicalURL: expectedCanonicalURL,
            expectedBundleID: expectedBundleID,
            expectedTeamID: expectedTeamID
        )
        let result = await Task.detached(priority: .userInitiated) {
            runOffMainLiveVerification(
                target: target,
                executablePathOfPID: executablePathOfPID,
                checkProcessLiveness: checkProcessLiveness,
                codeCheck: codeCheck
            )
        }.value
        if result == .processExited || result == .livenessUnknown { return result }
        return livenessPrecondition(await process.liveness()) ?? result
    }

    private static nonisolated func livenessPrecondition(_ liveness: ProcessLiveness) -> LaunchedProcessVerification? {
        switch liveness {
        case .exited: .processExited
        case .unknown: .livenessUnknown
        case .alive: nil
        }
    }

    private static nonisolated func failureOrLiveness(
        _ target: LiveVerificationTarget,
        reason: String,
        checkProcessLiveness: @Sendable (pid_t, UInt64?) -> ProcessLiveness
    ) -> LaunchedProcessVerification {
        switch checkProcessLiveness(target.pid, target.startTime) {
        case .exited: .processExited
        case .unknown: .livenessUnknown
        case .alive: .untrusted(reason: reason)
        }
    }

    private static nonisolated func codeFailureOrExited(
        _ target: LiveVerificationTarget,
        reason: String,
        checkProcessLiveness: @Sendable (pid_t, UInt64?) -> ProcessLiveness
    ) -> LaunchedProcessVerification {
        checkProcessLiveness(target.pid, target.startTime) == .exited ? .processExited : .untrusted(reason: reason)
    }

    private static nonisolated func runOffMainLiveVerification(
        target: LiveVerificationTarget,
        executablePathOfPID: @Sendable (pid_t) -> String?,
        checkProcessLiveness: @Sendable (pid_t, UInt64?) -> ProcessLiveness,
        codeCheck: @Sendable (pid_t, URL, String) -> AnchoredTeam.Check
    ) -> LaunchedProcessVerification {
        if let early = livenessPrecondition(checkProcessLiveness(target.pid, target.startTime)) {
            return early
        }
        guard let executablePath = executablePathOfPID(target.pid) else {
            return failureOrLiveness(target, reason: "missing-executable-path", checkProcessLiveness: checkProcessLiveness)
        }
        guard isExecutablePath(executablePath, insideCanonicalBundle: target.expectedCanonicalURL) else {
            return failureOrLiveness(target, reason: "executable-outside-bundle", checkProcessLiveness: checkProcessLiveness)
        }
        switch codeCheck(target.pid, target.expectedCanonicalURL, target.expectedBundleID) {
        case let .anchored(team):
            if team == target.expectedTeamID { return .verified }
            return codeFailureOrExited(target, reason: "team-mismatch", checkProcessLiveness: checkProcessLiveness)
        case let .refused(reason):
            return codeFailureOrExited(target, reason: reason, checkProcessLiveness: checkProcessLiveness)
        }
    }

    /// Builds a PID-addressed `kCoreEventClass` / `kAEReopenApplication` (`'aevt'`/`'rapp'`) Apple Event.
    static nonisolated func makeReopenAppleEvent(forPID pid: pid_t) -> NSAppleEventDescriptor {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        return NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
    }

    /// Launches a new process. The deadline is sampled after AppKit and bundle configuration work.
    @MainActor
    static func launchBundleLive(
        at url: URL,
        createsNewInstance: Bool,
        canIssue: () -> Bool
    ) async throws -> LaunchedProcess {
        let workspace = NSWorkspace.shared
        let app = try await issuePreparedLaunch(
            configure: {
                launchConfiguration(
                    createsNewApplicationInstance: createsNewInstance,
                    socketPath: ProfileSwitchAnnouncer.hostSocketPath(),
                    extraArguments: WidgetsRunActionLaunchArgument.forLaunch(of: url)
                )
            },
            canIssue: canIssue,
            open: { try await workspace.openApplication(at: url, configuration: $0) }
        )
        let pid = app.processIdentifier
        let initialQuery = pid > 0 ? queryKernelProc(pid: pid) : nil
        let (startTime, ownership) = launchAttribution(
            createsNewInstance: createsNewInstance,
            pid: pid,
            initialQuery: initialQuery
        )
        return LaunchedProcess(
            pid: pid,
            bundleIdentifier: app.bundleIdentifier,
            bundleURL: app.bundleURL,
            startTime: startTime,
            ownership: ownership,
            application: app,
            lookup: { NSRunningApplication(processIdentifier: pid) },
            matches: { $0.isEqual($1) },
            terminate: { $0.terminate() },
            forceTerminate: { $0.forceTerminate() },
            reopenAttempt: { targetApp, canCommitSend in
                dispatchLiveReopenEvent(pid: pid, isTerminated: { targetApp.isTerminated }, canCommitSend: canCommitSend)
            },
            activate: { targetApp in
                NSApp.yieldActivation(to: targetApp)
                _ = targetApp.activate(options: [.activateAllWindows])
            },
            liveness: {
                liveProcessLiveness(app: app, pid: pid, startTime: startTime)
            }
        )
    }

    @MainActor
    static func issuePreparedLaunch<Application>(
        configure: () -> NSWorkspace.OpenConfiguration,
        canIssue: () -> Bool,
        open: (NSWorkspace.OpenConfiguration) async throws -> Application
    ) async throws -> Application {
        let configuration = configure()
        guard canIssue() else { throw LaunchDeadlineExpired() }
        return try await open(configuration)
    }

    static nonisolated func dispatchLiveReopenEvent(
        pid: pid_t,
        isTerminated: () -> Bool,
        canCommitSend: () -> Bool,
        prepareSend: (pid_t) -> () -> OSStatus = { pid in
            let event = makeReopenAppleEvent(forPID: pid)
            let descriptor = event.aeDesc
            let mode = AESendMode(kAENoReply | kAENeverInteract)
            return { withExtendedLifetime(event) { AESendMessage(descriptor, nil, mode, 120) } }
        }
    ) -> ReopenSendAttempt {
        guard pid > 0, !isTerminated() else { return .notAttempted }
        let send = prepareSend(pid)
        guard canCommitSend() else { return .expired }
        let status = send()
        if status != noErr {
            Self.diagLog.warning("Module reopen Apple Event failed for pid \(Int(pid)): OSStatus \(Int(status))")
            return .sendFailed
        }
        return .sent
    }

    private static nonisolated func liveProcessLiveness(
        app: NSRunningApplication,
        pid: pid_t,
        startTime: UInt64?
    ) -> ProcessLiveness {
        switch processLiveness(pid: pid, expectedStartTime: startTime) {
        case .exited:
            return .exited
        case .unknown:
            return .unknown
        case .alive:
            guard let startTime, startTime > 0 else { return .unknown }
            if app.isTerminated { return .exited }
            guard let current = NSRunningApplication(processIdentifier: pid) else { return .unknown }
            if current.isTerminated { return .exited }
            return current.isEqual(app) ? .alive : .exited
        }
    }
}
