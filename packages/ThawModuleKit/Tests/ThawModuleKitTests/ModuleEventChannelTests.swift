//
//  ModuleEventChannelTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import os
import Testing
@testable import ThawModuleKit

@Suite("Module event channel")
struct ModuleEventChannelTests {
    private actor AsyncBox<Value: Sendable> {
        var values: [Value] = []

        func append(_ value: Value) {
            values.append(value)
        }

        func snapshot() -> [Value] {
            values
        }
    }

    /// Creates a short unique temporary root under `/tmp` so socket `sun_path` stays well within 104 bytes.
    private func makeShortTempRoot() throws -> URL {
        let name = "rbr-\(UUID().uuidString.prefix(8))"
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true).appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    /// Runs a tiny separate Python child process connecting to an AF_UNIX socket, sending a line, and reading until EOF.
    private func runSeparateClientProcess(
        socketPath: String,
        sendLine: String,
        timeoutSeconds: Double = 3
    ) async throws -> (pid: pid_t, receivedBytes: Data, exitStatus: Int32) {
        let script = """
        import socket, sys
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(\(timeoutSeconds))
        s.connect(sys.argv[1])
        data = sys.argv[2].encode('utf-8')
        if data:
            s.sendall(data)
        out = bytearray()
        while True:
            try:
                chunk = s.recv(4096)
                if not chunk:
                    break
                out.extend(chunk)
                if b'\\n' in out:
                    break
            except socket.timeout:
                break
        sys.stdout.buffer.write(out)
        s.close()
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script, socketPath, sendLine]
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let childPID = process.processIdentifier
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                process.waitUntilExit()
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: (childPID, data, process.terminationStatus))
            }
        }
    }

    @Test("M1: separate child process failing production team-only trust gate is rejected with zero bytes")
    func separateProcessWrongPeerIsRejectedWithZeroBytes() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let bundledScripts = root.appending(path: "Scripts.app", directoryHint: .isDirectory)

        // Uses UNMODIFIED production liveAuthenticator with a signed team host; /usr/bin/python3 is a real
        // separate process not signed by TEAM123456 and not <host>.module.automation.
        let readyCount = AsyncBox<ModuleIdentifier>()
        let config = ModuleEventServer.Configuration(
            hostBundleIdentifier: hostID,
            hostPID: getpid(),
            applicationSupport: root,
            temporaryDirectory: root,
            authenticator: ModuleEventServer.Configuration.liveAuthenticator(
                hostBundleIdentifier: hostID,
                ownSigning: { .team("TEAM123456") },
                resolveEnrollment: { _ in
                    HostPeerEnrollment(isEnabled: true, trackedProcess: nil, bundledModuleURL: bundledScripts)
                }
            )
        )
        let server = ModuleEventServer(
            configuration: config,
            onPeerReady: { role, _, _ in
                Task { await readyCount.append(role) }
            }
        )
        try #require(server.start())
        defer { server.stop() }
        let socketPath = try #require(server.socketPath)

        let readyFrame = try #require(
            ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID()))
        )
        let sendText = try #require(String(data: readyFrame, encoding: .utf8))
        let result = try await runSeparateClientProcess(socketPath: socketPath, sendLine: sendText)

        #expect(result.pid != getpid())
        #expect(result.receivedBytes.isEmpty, "Untrusted separate process must receive 0 bytes")
        #expect(await readyCount.snapshot().isEmpty)
    }

    @Test("Separate child process authenticates via real LOCAL_PEERTOKEN and SecCodeCopyGuestWithAttributes")
    func separateProcessPeerAuthenticatesViaLocalPeerToken() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let ownASID = try #require(AnchoredTeam.ownAuditSessionID())

        let observedPeers = AsyncBox<AnchoredTeam.PeerIdentity>()
        let readyPeers = AsyncBox<ModuleEventServer.PeerProcessKey>()

        // Signing-policy seam (mirroring AnchoredTeamTests): runs REAL LOCAL_PEERTOKEN + REAL
        // AnchoredTeam.ofAuditToken (SecCodeCopyGuestWithAttributes + SecCodeCheckValidity) against the
        // separate child executable, then applies CI-safe team substitution because test binaries are .noTeam.
        let config = ModuleEventServer.Configuration(
            hostBundleIdentifier: hostID,
            hostPID: getpid(),
            applicationSupport: root,
            temporaryDirectory: root,
            authenticator: { tokenData in
                guard let peer = AnchoredTeam.ofAuditToken(tokenData) else {
                    return .deny("audit-token-unreadable")
                }
                await observedPeers.append(peer)
                guard peer.pid > 0, peer.pid != getpid(), peer.euid == getuid(), peer.asid == ownASID, peer.isCodeValid else {
                    return .deny("peer-check-failed")
                }
                let startTime = ModuleHostLink.Environment.processStartTime(peer.pid)
                return .allow(ModuleEventServer.AuthenticatedPeer(role: .scripts, identity: peer, startTime: startTime))
            }
        )
        let switchEvent = ProfileSwitch(
            profileID: UUID(),
            profileName: "Focus",
            previousProfileID: nil,
            previousProfileName: nil
        )
        @MainActor
        final class ServerHolder {
            var server: ModuleEventServer?
        }
        let holder = await MainActor.run { ServerHolder() }
        let server = ModuleEventServer(
            configuration: config,
            onPeerReady: { role, key, _ in
                Task { await readyPeers.append(key) }
                holder.server?.send(to: role) { seq in
                    .profileSwitch(sequence: seq, switchID: switchEvent.switchID, phase: .willApply, event: switchEvent)
                }
            }
        )
        await MainActor.run { holder.server = server }
        try #require(server.start())
        defer { server.stop() }
        let socketPath = try #require(server.socketPath)

        let readyFrame = try #require(ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID())))
        let sendText = try #require(String(data: readyFrame, encoding: .utf8))
        let result = try await runSeparateClientProcess(socketPath: socketPath, sendLine: sendText)

        let peers = await observedPeers.snapshot()
        let verifiedPeer = try #require(peers.first)
        #expect(verifiedPeer.pid == result.pid)
        #expect(verifiedPeer.pid != getpid())
        #expect(verifiedPeer.euid == getuid())
        #expect(verifiedPeer.asid == ownASID)
        #expect(verifiedPeer.isCodeValid)
        #expect(verifiedPeer.bundleURL != nil)

        #expect(!result.receivedBytes.isEmpty)
        let line = result.receivedBytes.last == 0x0A ? Data(result.receivedBytes.dropLast()) : result.receivedBytes
        let decoded = ModuleEventFraming.decodeHostEvent(from: line)
        #expect(decoded == .profileSwitch(sequence: 1, switchID: switchEvent.switchID, phase: .willApply, event: switchEvent))
    }

    @Test("M2: trust matrix enforces team-only host, all-roles isEnabled, and tracked PID or bundled path binding")
    func trustMatrixEnforcesTeamOnlyAndProcessOrBundledBinding() {
        let hostID = "com.example.rebrab"
        let team = "TEAM123456"
        let ownUID: uid_t = 501
        let ownASID: au_asid_t = 100_005
        let bundledScripts = URL(fileURLWithPath: "/Applications/Rebrab.app/Contents/Library/Modules/Scripts.app")
        let oldCopyScripts = URL(fileURLWithPath: "/Applications/OldRebrab.app/Contents/Library/Modules/Scripts.app")
        let bundledTriggers = URL(fileURLWithPath: "/Applications/Rebrab.app/Contents/Library/Modules/Triggers.app")
        let bundledWidgets = URL(fileURLWithPath: "/Applications/Rebrab.app/Contents/Library/Modules/Widgets.app")

        func peer(
            pid: pid_t = 400,
            euid: uid_t = ownUID,
            asid: au_asid_t = ownASID,
            bundleID: String? = "\(hostID).module.automation",
            url: URL? = bundledScripts,
            team: String? = team,
            isCodeValid: Bool = true
        ) -> AnchoredTeam.PeerIdentity {
            AnchoredTeam.PeerIdentity(
                pid: pid,
                euid: euid,
                asid: asid,
                pidVersion: 7,
                bundleIdentifier: bundleID,
                bundleURL: url,
                team: team,
                isCodeValid: isCodeValid
            )
        }

        let tracked = HostPeerEnrollment(
            isEnabled: true,
            trackedProcess: .init(pid: 400, startTime: 12_345, bundleURL: bundledScripts),
            bundledModuleURL: bundledScripts
        )

        // Valid tracked peer passes.
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(),
                peerStartTime: 12_345,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .allow(.scripts)
        )

        // Hand-launched bundled copy passes when no tracked PID is active and module is enabled.
        let handLaunched = HostPeerEnrollment(isEnabled: true, trackedProcess: nil, bundledModuleURL: bundledScripts)
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(pid: 900),
                peerStartTime: 99_999,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in handLaunched }
            ) == .allow(.scripts)
        )

        // M2: same-team peer outside bundled path is rejected even when no tracked PID is active.
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(pid: 900, url: oldCopyScripts),
                peerStartTime: 99_999,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in handLaunched }
            ) == .deny("peer-not-bundled-copy")
        )

        // Same-team peer with different PID while a tracked PID is active is rejected.
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(pid: 401),
                peerStartTime: 12_345,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .deny("peer-pid-mismatch-with-tracked")
        )

        // Recycled PID (different start time) is rejected.
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(pid: 400),
                peerStartTime: 55_555,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .deny("peer-start-time-mismatch")
        )

        // Carbon R1: disabled module is rejected for ALL THREE roles (scripts, triggers, widgets).
        for (role, url) in [
            (ModuleIdentifier.scripts, bundledScripts),
            (ModuleIdentifier.triggers, bundledTriggers),
            (ModuleIdentifier.widgets, bundledWidgets),
        ] {
            let disabled = HostPeerEnrollment(isEnabled: false, trackedProcess: nil, bundledModuleURL: url)
            #expect(
                ModuleEventTrust.evaluateHostPeer(
                    peer: peer(bundleID: "\(hostID).module.\(role.rawValue)", url: url),
                    peerStartTime: 12_345,
                    ownSigning: .team(team),
                    ownBundleIdentifier: hostID,
                    ownUID: ownUID,
                    ownAuditSession: ownASID,
                    enrollment: { _ in disabled }
                ) == .deny("module-disabled")
            )
        }

        // .noTeam / .unverified host accepts nothing (team-only host).
        for hostSigning in [AnchoredTeam.OwnSigning.noTeam, .unverified] {
            #expect(
                ModuleEventTrust.evaluateHostPeer(
                    peer: peer(),
                    peerStartTime: 12_345,
                    ownSigning: hostSigning,
                    ownBundleIdentifier: hostID,
                    ownUID: ownUID,
                    ownAuditSession: ownASID,
                    enrollment: { _ in tracked }
                ) == .deny("host-not-team-signed")
            )
        }

        // Wrong team, noTeam peer, wrong UID, wrong ASID, wrong bundle ID, invalid code are all refused.
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(team: "OTHER99999"),
                peerStartTime: 12_345,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .deny("peer-team-mismatch")
        )
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(team: nil),
                peerStartTime: 12_345,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .deny("peer-team-mismatch")
        )
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(euid: 502),
                peerStartTime: 12_345,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .deny("peer-process-boundary-mismatch")
        )
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(asid: 999),
                peerStartTime: 12_345,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .deny("peer-process-boundary-mismatch")
        )
        #expect(
            ModuleEventTrust.evaluateHostPeer(
                peer: peer(bundleID: "com.evil.other"),
                peerStartTime: 12_345,
                ownSigning: .team(team),
                ownBundleIdentifier: hostID,
                ownUID: ownUID,
                ownAuditSession: ownASID,
                enrollment: { _ in tracked }
            ) == .deny("peer-bundle-id-mismatch")
        )
    }

    @Test("M4: socket directory rejects symlinks, enforces 0700/0600, preserves non-sockets on sweep, and verifies (dev, ino)")
    func socketDirectoryChecksRejectSymlinkWrongModeAndPreserveNonSocketsOnSweep() throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: outside) }

        // 1. Parent <hostBundleID> symlink rejected (Carbon R2).
        let symlinkParentHost = "sym-parent"
        let parentLink = root.appending(path: symlinkParentHost)
        try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: outside)
        let parentResolution = try #require(
            ModuleEventSocketPath.resolve(hostBundleIdentifier: symlinkParentHost, hostPID: getpid(), applicationSupport: root, temporaryDirectory: nil)
        )
        #expect(ModuleEventDirectory.openVerified(resolution: parentResolution) == nil)

        // 2. Leaf Run symlink rejected (O_NOFOLLOW).
        let symlinkLeafHost = "sym-leaf"
        let leafParent = root.appending(path: symlinkLeafHost, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leafParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: leafParent.appending(path: "Run"), withDestinationURL: outside)
        let leafResolution = try #require(
            ModuleEventSocketPath.resolve(hostBundleIdentifier: symlinkLeafHost, hostPID: getpid(), applicationSupport: root, temporaryDirectory: nil)
        )
        #expect(ModuleEventDirectory.openVerified(resolution: leafResolution) == nil)

        // 3. Loose 0755 Run directory is tightened to 0700.
        let hostID = "mode-test"
        let runDirURL = root.appending(path: "\(hostID)/Run", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDirURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        chmod(runDirURL.path, 0o755)
        let verified = try #require(
            ModuleEventDirectory.openVerified(hostBundleIdentifier: hostID, hostPID: getpid(), applicationSupport: root, temporaryDirectory: nil)
        )
        defer { verified.closeDescriptor() }
        var dirStat = stat()
        #expect(fstat(verified.dirFD, &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)

        // 4. Sweep removes ONLY dead-PID S_IFSOCK owned by getuid(), sparing regular files, symlinks, dirs, and live sockets.
        func bindSocket(named name: String) throws -> Int32 {
            let path = "\(verified.directoryPath)/\(name)"
            let fd = try #require(ModuleEventSocketOps.bindListeningSocket(at: path, backlog: 4))
            return fd
        }
        let deadSockFD = try bindSocket(named: "e-999991.sock")
        Darwin.close(deadSockFD)
        let liveSockFD = try bindSocket(named: "e-999992.sock")
        defer { Darwin.close(liveSockFD) }

        let regularFile = URL(fileURLWithPath: verified.directoryPath).appending(path: "e-999993.sock")
        try Data("keep".utf8).write(to: regularFile)
        let symlinkFile = URL(fileURLWithPath: verified.directoryPath).appending(path: "e-999994.sock")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: regularFile)
        let subdir = URL(fileURLWithPath: verified.directoryPath).appending(path: "e-999995.sock", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: false)
        let oddName = URL(fileURLWithPath: verified.directoryPath).appending(path: "e-01.sock")
        try Data("odd".utf8).write(to: oddName)

        let removed = verified.sweepDeadSockets(ownPID: getpid(), isPIDAlive: { pid in pid == 999_992 })
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: "\(verified.directoryPath)/e-999991.sock"))
        #expect(FileManager.default.fileExists(atPath: "\(verified.directoryPath)/e-999992.sock"))
        #expect(FileManager.default.fileExists(atPath: regularFile.path))
        #expect(FileManager.default.fileExists(atPath: symlinkFile.path))
        #expect(FileManager.default.fileExists(atPath: subdir.path))
        #expect(FileManager.default.fileExists(atPath: oddName.path))

        // 5. Bind conflict on a regular file fails closed without unlinking it.
        let ownFile = URL(fileURLWithPath: verified.directoryPath).appending(path: verified.socketName)
        try Data("conflict".utf8).write(to: ownFile)
        #expect(!verified.prepareForBind())
        #expect(FileManager.default.fileExists(atPath: ownFile.path))
        try FileManager.default.removeItem(at: ownFile)

        // 6. Bind, secure 0600, and verify (dev, ino) prevents unlinking a replaced file.
        #expect(verified.prepareForBind())
        let boundFD = try #require(ModuleEventSocketOps.bindListeningSocket(at: verified.socketPath, backlog: 16))
        defer { Darwin.close(boundFD) }
        #expect(verified.secureBoundSocket() != nil)
        var sockStat = stat()
        #expect(lstat(verified.socketPath, &sockStat) == 0)
        #expect((sockStat.st_mode & 0o777) == 0o600)
        #expect(verified.isBoundSocketIntact())

        // Replace socket with a regular file -> isBoundSocketIntact turns false and unlinkBoundSocket refuses.
        try FileManager.default.removeItem(atPath: verified.socketPath)
        try Data("replacement".utf8).write(to: URL(fileURLWithPath: verified.socketPath))
        #expect(!verified.isBoundSocketIntact())
        #expect(!verified.unlinkBoundSocket())
        #expect(FileManager.default.fileExists(atPath: verified.socketPath))
    }

    @Test("Socket path validates 104-byte sun_path for primary and deterministic fallback")
    func socketPathValidatesSunPathLengthForPrimaryAndDeterministicFallback() throws {
        let shortSupport = URL(fileURLWithPath: "/tmp/s", isDirectory: true)
        let shortTemp = URL(fileURLWithPath: "/tmp/t", isDirectory: true)
        let primary = try #require(
            ModuleEventSocketPath.resolve(
                hostBundleIdentifier: "com.amanthanvi.rebrab",
                hostPID: 1234,
                applicationSupport: shortSupport,
                temporaryDirectory: shortTemp
            )
        )
        #expect(!primary.isFallback)
        #expect(primary.socketPath == "/tmp/s/com.amanthanvi.rebrab/Run/e-1234.sock")
        #expect(primary.socketPath.utf8.count + 1 <= ModuleEventSocketPath.maxSunPathLength)

        // Long Application Support forces deterministic fallback.
        let longSupport = URL(fileURLWithPath: "/Users/\(String(repeating: "a", count: 80))/Library/Application Support", isDirectory: true)
        let fallback = try #require(
            ModuleEventSocketPath.resolve(
                hostBundleIdentifier: "com.amanthanvi.rebrab",
                hostPID: 1234,
                applicationSupport: longSupport,
                temporaryDirectory: shortTemp
            )
        )
        #expect(fallback.isFallback)
        #expect(fallback.socketPath.utf8.count + 1 <= ModuleEventSocketPath.maxSunPathLength)
        #expect(fallback.leafName == ModuleEventSocketPath.fallbackLeafName(hostBundleIdentifier: "com.amanthanvi.rebrab"))

        // Both exceeding 103 UTF-8 bytes fails closed (nil, never truncated).
        let longTemp = URL(fileURLWithPath: "/tmp/\(String(repeating: "b", count: 95))", isDirectory: true)
        #expect(
            ModuleEventSocketPath.resolve(
                hostBundleIdentifier: "com.amanthanvi.rebrab",
                hostPID: 1234,
                applicationSupport: longSupport,
                temporaryDirectory: longTemp
            ) == nil
        )

        // Live Darwin user temp dir comes from confstr(_CS_DARWIN_USER_TEMP_DIR), not empty.
        let darwinTemp = try #require(ModuleEventSocketPath.darwinUserTempDirectory())
        #expect(!darwinTemp.path.isEmpty)
    }

    @Test("M3: stalled peer exceeding outbound cap is dropped without blocking main actor, and oversize inbound closes")
    func stalledPeerExceedingOutboundCapIsDroppedWithoutBlockingMainActor() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let ready = AsyncBox<ModuleIdentifier>()
        let disconnected = AsyncBox<ModuleIdentifier>()

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                maxOutboundFrames: 8,
                maxOutboundBytes: 4096,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad-token") }
                    return .allow(.init(role: .scripts, identity: peer, startTime: nil))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } },
            onPeerDisconnected: { role, _ in Task { await disconnected.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let socketPath = try #require(server.socketPath)

        // Connect a peer that sends ready and NEVER reads, with a small receive buffer so writes hit EAGAIN fast.
        let peerFD = try #require(ModuleEventSocketOps.connectNonBlocking(to: socketPath))
        defer { Darwin.close(peerFD) }
        var smallBuf: Int32 = 1024
        _ = setsockopt(peerFD, SOL_SOCKET, SO_RCVBUF, &smallBuf, socklen_t(MemoryLayout<Int32>.size))
        let readyBytes = try #require(ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID())))
        _ = readyBytes.withUnsafeBytes { raw in
            Darwin.write(peerFD, raw.baseAddress, readyBytes.count)
        }
        #expect(await waitUntil { await !ready.snapshot().isEmpty })

        // Flood outbound frames from @MainActor; main actor must return promptly and drop the stalled peer.
        let payloadName = String(repeating: "X", count: 500)
        let mainElapsed: Duration = await MainActor.run {
            let started = ContinuousClock.now
            for _ in 0 ..< 256 {
                let sw = ProfileSwitch(profileID: UUID(), profileName: payloadName, previousProfileID: nil, previousProfileName: nil)
                server.send(to: .scripts) { seq in
                    .profileSwitch(sequence: seq, switchID: sw.switchID, phase: .willApply, event: sw)
                }
            }
            return ContinuousClock.now - started
        }
        #expect(mainElapsed < .seconds(2), "Main actor must never block on a stalled peer")
        #expect(await waitUntil { await !disconnected.snapshot().isEmpty }, "Stalled peer must be dropped")

        // Oversize inbound line (> 16 KiB) immediately closes the peer connection.
        let peerFD2 = try #require(ModuleEventSocketOps.connectNonBlocking(to: socketPath))
        defer { Darwin.close(peerFD2) }
        let huge = Data(repeating: 0x41, count: ModuleEventFraming.maxLineBytes + 64) + Data([0x0A])
        var sentBytes = 0
        let writeDeadline = ContinuousClock.now + .seconds(2)
        while sentBytes < huge.count, ContinuousClock.now < writeDeadline {
            let written = huge.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(peerFD2, base.advanced(by: sentBytes), huge.count - sentBytes)
            }
            if written > 0 {
                sentBytes += written
            } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                try? await Task.sleep(for: .milliseconds(5))
            } else {
                break
            }
        }
        let closed = await waitUntil {
            var byte: UInt8 = 0
            let n = Darwin.read(peerFD2, &byte, 1)
            return n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
        }
        #expect(closed)
    }

    @Test("M5: reconnect to restarted host accepts reset sequence=1; bare EOF reconnects without quitting")
    func reconnectToRestartedHostAcceptsResetSequence() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let pidVersionCounter = AsyncBox<Int32>()

        let received = AsyncBox<ModuleHostEvent>()
        let disconnects = AsyncBox<Bool>()
        let connected = AsyncBox<HostIncarnation>()

        func makeServer() throws -> ModuleEventServer {
            let server = ModuleEventServer(
                configuration: ModuleEventServer.Configuration(
                    hostBundleIdentifier: hostID,
                    hostPID: getpid(),
                    applicationSupport: root,
                    temporaryDirectory: root,
                    authenticator: { tokenData in
                        guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad-token") }
                        return .allow(.init(role: .triggers, identity: peer, startTime: nil))
                    }
                )
            )
            try #require(server.start())
            return server
        }

        // First host server (incarnation pidVersion = 1)
        let server1 = try makeServer()
        await pidVersionCounter.append(1)

        let lock = NSLock()
        nonisolated(unsafe) var currentHostVersion: Int32 = 1
        let client = ModuleEventClient(
            configuration: ModuleEventClient.Configuration(
                role: .triggers,
                hostBundleIdentifier: hostID,
                hostProcessIdentifier: getpid(),
                socketPathHint: nil,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                backoffDelays: [0.05, 0.1],
                watchRunningApps: false,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    let ver = lock.withLock { currentHostVersion }
                    return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: ver))
                }
            ),
            onConnected: { inc in Task { await connected.append(inc) } },
            onEvent: { event, _ in Task { await received.append(event) } },
            onDisconnected: { _, didQuit in Task { await disconnects.append(didQuit) } }
        )
        await client.start()
        defer { Task { @MainActor in client.stop() } }

        #expect(await waitUntil { await connected.snapshot().count == 1 })
        let token1 = UUID()
        let profile1 = UUID()
        server1.send(to: .triggers) { seq in
            .activeProfileChanged(sequence: seq, revision: 1, activeProfileID: profile1, activeProfileName: "One", ownershipToken: token1, origin: .snapshot)
        }
        server1.send(to: .triggers) { seq in
            .activeProfileChanged(sequence: seq, revision: 2, activeProfileID: profile1, activeProfileName: "Two", ownershipToken: token1, origin: .profileApply(requestID: nil))
        }
        #expect(await waitUntil { await received.snapshot().count == 2 })

        // Bare EOF without hostQuitting -> didQuit == false, client reconnects to restarted host (incarnation 2)
        // whose sequence resets to 1, and accepts sequence=1!
        server1.stop()
        #expect(await waitUntil { await disconnects.snapshot() == [false] })

        lock.withLock { currentHostVersion = 2 }
        let server2 = try makeServer()
        defer { server2.stop() }

        #expect(await waitUntil { await connected.snapshot().count == 2 })
        let profile2 = UUID()
        server2.send(to: .triggers) { seq in
            .activeProfileChanged(sequence: seq, revision: 1, activeProfileID: profile2, activeProfileName: "Fresh", ownershipToken: UUID(), origin: .snapshot)
        }
        #expect(await waitUntil { await received.snapshot().count == 3 })
        let last = await received.snapshot().last
        #expect(last?.sequence == 1)
        if case let .activeProfileChanged(_, _, id, _, _, _) = last {
            #expect(id == profile2)
        } else {
            Issue.record("Expected activeProfileChanged with reset sequence=1")
        }
    }

    @Test("Carbon R4: client retries initial ENOENT and probes all candidate host PIDs past --settings child")
    func clientRetriesInitialENOENTAndProbesAllCandidatePIDs() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let fakeSettingsPID: pid_t = getpid() - 1 > 0 ? getpid() - 1 : 99_991

        // 1. Candidate socket paths include BOTH the --settings child PID and the real host PID.
        let candidates = ModuleEventClient.candidateSocketPaths(
            hostBundleIdentifier: hostID,
            hostProcessIdentifier: nil,
            socketPathHint: nil,
            moduleBundleURL: nil,
            applicationSupport: root,
            temporaryDirectory: root,
            runningHosts: [
                .init(processIdentifier: fakeSettingsPID, bundleIdentifier: hostID, bundleURL: nil),
                .init(processIdentifier: getpid(), bundleIdentifier: hostID, bundleURL: nil),
            ],
            isPIDAlive: { _ in true }
        )
        #expect(candidates.hasLiveCandidateHost)
        #expect(candidates.paths.contains { $0.hasSuffix("/e-\(fakeSettingsPID).sock") })
        #expect(candidates.paths.contains { $0.hasSuffix("/e-\(getpid()).sock") })

        // 2. Client starts BEFORE server binds (initial ENOENT), skips fakeSettingsPID with no socket, and connects once server starts.
        let connected = AsyncBox<HostIncarnation>()
        let client = ModuleEventClient(
            configuration: ModuleEventClient.Configuration(
                role: .triggers,
                hostBundleIdentifier: hostID,
                hostProcessIdentifier: nil,
                socketPathHint: nil,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                backoffDelays: [0.05, 0.05],
                watchRunningApps: false,
                runningHosts: {
                    [
                        .init(processIdentifier: fakeSettingsPID, bundleIdentifier: hostID, bundleURL: nil),
                        .init(processIdentifier: getpid(), bundleIdentifier: hostID, bundleURL: nil),
                    ]
                },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                }
            ),
            onConnected: { inc in Task { await connected.append(inc) } }
        )
        await client.start()
        defer { Task { @MainActor in client.stop() } }

        // Let at least one ENOENT retry happen before server starts.
        try await Task.sleep(for: .milliseconds(120))
        #expect(await connected.snapshot().isEmpty)

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil))
                }
            )
        )
        try #require(server.start())
        defer { server.stop() }

        #expect(await waitUntil { await connected.snapshot().count == 1 })
    }

    @Test("Sol 1 & Opus N4/N5: disabled module mid-handshake cannot become ready and stale enrollment generation gets zero deliveries")
    func disabledModuleMidHandshakeCannotBecomeReadyAndReceivesZeroDeliveries() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let gen0 = ModuleEnrollmentGeneration(roleGeneration: 1)
        let gen1 = ModuleEnrollmentGeneration(roleGeneration: 2)
        let statusLock = OSAllocatedUnfairLock<RoleEnrollmentStatus>(initialState: .active(gen0))
        let ready = AsyncBox<ModuleIdentifier>()
        let disconnected = AsyncBox<ModuleIdentifier>()
        let authGate = AsyncStream<Void>.makeStream()
        let authStarted = AsyncBox<Int>()

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { _ in statusLock.withLock { $0 } },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    let attempt = await authStarted.snapshot().count
                    await authStarted.append(attempt)
                    if attempt == 0 {
                        // Part A: authenticate cleanly for .scripts with gen0, leave pending until ready.
                        return .allow(.init(role: .scripts, identity: peer, startTime: nil, enrollmentGeneration: gen0))
                    } else if attempt == 1 {
                        // Part B: block mid-auth for .triggers while host disables it.
                        for await _ in authGate.stream {}
                        return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen0))
                    } else {
                        // Part C: allow .widgets with gen0 so delivery recheck can be tested.
                        return .allow(.init(role: .widgets, identity: peer, startTime: nil, enrollmentGeneration: gen0))
                    }
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } },
            onPeerDisconnected: { role, _ in Task { await disconnected.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        // Part A: peer authenticated into pending slot (before ready), then host calls disconnect(.scripts).
        let fdA = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fdA) }
        #expect(await waitUntil { await authStarted.snapshot().count == 1 })
        try await Task.sleep(for: .milliseconds(30))
        server.disconnect(module: .scripts)
        try await Task.sleep(for: .milliseconds(30))
        if let readyFrame = ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID())) {
            _ = readyFrame.withUnsafeBytes { Darwin.write(fdA, $0.baseAddress, $0.count) }
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(await ready.snapshot().isEmpty)

        // Part B: peer is mid-auth when host calls disconnect(.triggers) -> never completes enrollment.
        let fdB = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fdB) }
        #expect(await waitUntil { await authStarted.snapshot().count == 2 })
        server.disconnect(module: .triggers)
        try await Task.sleep(for: .milliseconds(30))
        authGate.continuation.finish()
        try await Task.sleep(for: .milliseconds(40))
        if let readyFrame = ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())) {
            _ = readyFrame.withUnsafeBytes { Darwin.write(fdB, $0.baseAddress, $0.count) }
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(await ready.snapshot().isEmpty)

        // Part C: active peer with gen0 gets zero bytes once generation advances to gen1 AND fires onPeerDisconnected.
        let fdC = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fdC) }
        #expect(await waitUntil { await authStarted.snapshot().count == 3 })
        try await Task.sleep(for: .milliseconds(30))
        let readyC = try #require(ModuleEventFraming.encode(.ready(module: .widgets, incarnation: UUID())))
        _ = readyC.withUnsafeBytes { Darwin.write(fdC, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot() == [.widgets] })

        statusLock.withLock { $0 = .active(gen1) }
        let makeEventCalled = OSAllocatedUnfairLock(initialState: false)
        server.send(to: .widgets) { seq in
            makeEventCalled.withLock { $0 = true }
            return .hostQuitting(sequence: seq)
        }
        try await Task.sleep(for: .milliseconds(80))
        var probe = [UInt8](repeating: 0, count: 64)
        let n = Darwin.read(fdC, &probe, probe.count)
        #expect(!makeEventCalled.withLock { $0 }, "send(to:) must reject stale generation before invoking makeEvent")
        #expect(n == 0, "Stale generation peer must be closed with zero bytes delivered, got n=\(n)")
        #expect(await waitUntil { await disconnected.snapshot().contains(.widgets) })
    }

    @Test("Opus S-B: auth and ready enrollment-generation checks independently reject stale peers without disconnect")
    func authAndReadyEnrollmentGenerationChecksRejectStalePeersIndependently() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let gen1 = ModuleEnrollmentGeneration(roleGeneration: 1)
        let gen2 = ModuleEnrollmentGeneration(roleGeneration: 2)
        let gen3 = ModuleEnrollmentGeneration(roleGeneration: 3)
        let statusLock = OSAllocatedUnfairLock<RoleEnrollmentStatus>(initialState: .active(gen1))
        let authGate = AsyncStream<Void>.makeStream()
        let authAttempt = OSAllocatedUnfairLock(initialState: 0)
        let ready = AsyncBox<ModuleIdentifier>()

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                handshakeTimeoutSeconds: 5,
                currentEnrollmentStatus: { _ in statusLock.withLock { $0 } },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    let idx = authAttempt.withLock { current -> Int in
                        let next = current + 1
                        current = next
                        return next
                    }
                    if idx == 1 {
                        // Part A: pause mid-auth holding gen1; caller advances statusLock to gen2 before releasing.
                        for await _ in authGate.stream {}
                        return .allow(.init(role: .scripts, identity: peer, startTime: nil, enrollmentGeneration: gen1))
                    }
                    // Part B: complete auth cleanly at gen2 while statusLock is still gen2.
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen2))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        // Part A: advance generation during auth with NO disconnect and NO ready sent -> immediate EOF proves auth check fired.
        let fdA = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fdA) }
        #expect(await waitUntil { authAttempt.withLock { $0 } == 1 })
        statusLock.withLock { $0 = .active(gen2) }
        authGate.continuation.finish()
        #expect(await waitUntil(timeout: .milliseconds(500)) {
            var buf = [UInt8](repeating: 0, count: 16)
            return Darwin.read(fdA, &buf, buf.count) == 0
        }, "Auth-phase enrollment generation check must close stale peer before ready arrives")

        // Part B: auth succeeds at gen2 (socket stays open), then generation advances to gen3 BEFORE ready -> ready check rejects.
        let fdB = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fdB) }
        #expect(await waitUntil { authAttempt.withLock { $0 } == 2 })
        try await Task.sleep(for: .milliseconds(40))
        var preReadyProbe = [UInt8](repeating: 0, count: 16)
        let preReadyRead = Darwin.read(fdB, &preReadyProbe, preReadyProbe.count)
        #expect(preReadyRead == -1 && (errno == EAGAIN || errno == EWOULDBLOCK), "Authenticated peer should still be open before ready")

        statusLock.withLock { $0 = .active(gen3) }
        let readyFrame = try #require(ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())))
        _ = readyFrame.withUnsafeBytes { Darwin.write(fdB, $0.baseAddress, $0.count) }
        #expect(await waitUntil(timeout: .milliseconds(500)) {
            var buf = [UInt8](repeating: 0, count: 16)
            return Darwin.read(fdB, &buf, buf.count) == 0
        }, "Ready-phase enrollment generation check must reject and close stale peer")
        try await Task.sleep(for: .milliseconds(40))
        #expect(await ready.snapshot().isEmpty)
    }

    @Test("Sol 3 & Opus N-3: queued ordinary delivery crossing quit drain does not close live peer before hostQuitting")
    func queuedOrdinarySendCrossingQuitDrainStillDeliversHostQuitting() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let gen1 = ModuleEnrollmentGeneration(roleGeneration: 1)
        let statusLock = OSAllocatedUnfairLock<RoleEnrollmentStatus>(initialState: .active(gen1))
        let ready = AsyncBox<ModuleIdentifier>()

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { _ in statusLock.withLock { $0 } },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen1))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        let received = AsyncBox<ModuleHostEvent>()
        let client = ModuleEventClient(
            configuration: ModuleEventClient.Configuration(
                role: .triggers,
                hostBundleIdentifier: hostID,
                hostProcessIdentifier: nil,
                socketPathHint: path,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                watchRunningApps: false,
                runningHosts: { [.init(processIdentifier: getpid(), bundleIdentifier: hostID, bundleURL: nil)] },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                }
            ),
            onEvent: { event, _ in Task { await received.append(event) } }
        )
        await client.start()
        defer { Task { @MainActor in client.stop() } }
        #expect(await waitUntil { await ready.snapshot() == [.triggers] })

        // Simulate prepareForHostQuit() transitioning to .quittingDrain BEFORE a queued ordinary send runs,
        // followed by broadcastHostQuitting() clearing the status only after queuing the quit notice.
        statusLock.withLock { $0 = .quittingDrain(gen1) }
        server.send(to: .triggers) { seq in
            .activeProfileChanged(
                sequence: seq,
                revision: 99,
                activeProfileID: UUID(),
                activeProfileName: "SuppressedDuringDrain",
                ownershipToken: UUID(),
                origin: .profileApply(requestID: nil)
            )
        }
        server.broadcastHostQuitting(onBroadcastQueued: {
            statusLock.withLock { $0 = .unavailable }
        })

        #expect(await waitUntil {
            await received.snapshot().contains {
                if case .hostQuitting = $0 { return true }
                return false
            }
        }, "Live peer must still receive hostQuitting after an ordinary send hits quittingDrain")
        let events = await received.snapshot()
        #expect(events.count == 1, "Ordinary traffic must be dropped during quittingDrain while hostQuitting is delivered")
        #expect(statusLock.withLock { $0 } == .unavailable)
    }

    @Test("Sol B2 & Opus N-5: resumed writeSource rechecks enrollment generation and disconnect fires onPeerDisconnected")
    func resumedWriteSourceRechecksGenerationAndDisconnectCallbackFires() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let gen1 = ModuleEnrollmentGeneration(roleGeneration: 1)
        let gen2 = ModuleEnrollmentGeneration(roleGeneration: 2)
        let statusLock = OSAllocatedUnfairLock<[ModuleIdentifier: RoleEnrollmentStatus]>(
            initialState: [.triggers: .active(gen1), .scripts: .active(gen1)]
        )
        let ready = AsyncBox<ModuleIdentifier>()
        let disconnected = AsyncBox<ModuleIdentifier>()
        let authRole = OSAllocatedUnfairLock<ModuleIdentifier>(initialState: .triggers)

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { role in statusLock.withLock { $0[role] ?? .unavailable } },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    let role = authRole.withLock { $0 }
                    return .allow(.init(role: role, identity: peer, startTime: nil, enrollmentGeneration: gen1))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } },
            onPeerDisconnected: { role, _ in Task { await disconnected.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        // 1. Fill AF_UNIX send buffer (default 8 KB on macOS) so trailing frames queue behind EAGAIN on writeSource.
        let fd = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fd) }
        try await Task.sleep(for: .milliseconds(30))
        let readyTriggers = try #require(ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())))
        _ = readyTriggers.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot() == [.triggers] })

        let padding = String(repeating: "x", count: 900)
        let totalFrames = 32
        for idx in 0 ..< totalFrames {
            server.send(to: .triggers) { seq in
                .activeProfileChanged(
                    sequence: seq,
                    revision: UInt64(idx + 1),
                    activeProfileID: UUID(),
                    activeProfileName: "\(idx)-\(padding)",
                    ownershipToken: UUID(),
                    origin: .profileApply(requestID: nil)
                )
            }
        }
        try await Task.sleep(for: .milliseconds(60))

        // Advance enrollment generation while queued writes wait on writeSource (no disconnect call!).
        statusLock.withLock { $0[.triggers] = .active(gen2) }

        // Drain the client socket until EOF; resumed writeSource must detect stale generation and abort remaining frames.
        var accumulated = Data()
        var scratch = [UInt8](repeating: 0, count: 4096)
        let deadline = ContinuousClock.now + .seconds(2)
        var sawEOF = false
        while ContinuousClock.now < deadline {
            let n = Darwin.read(fd, &scratch, scratch.count)
            if n > 0 {
                accumulated.append(contentsOf: scratch[0 ..< n])
            } else if n == 0 {
                sawEOF = true
                break
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                try await Task.sleep(for: .milliseconds(10))
            } else {
                break
            }
        }
        let deliveredLines = accumulated.split(separator: 0x0A).count
        #expect(sawEOF, "Resumed writeSource must close connection on stale generation")
        #expect(deliveredLines < totalFrames, "Queued frames waiting on writeSource must not flush after generation change (\(deliveredLines)/\(totalFrames))")
        #expect(await waitUntil { await disconnected.snapshot().contains(.triggers) })

        // 2. Opus N-5: host-initiated disconnect(module:) also invokes onPeerDisconnected.
        authRole.withLock { $0 = .scripts }
        let fdScripts = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fdScripts) }
        try await Task.sleep(for: .milliseconds(30))
        let readyScripts = try #require(ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID())))
        _ = readyScripts.withUnsafeBytes { Darwin.write(fdScripts, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot().contains(.scripts) })
        server.disconnect(module: .scripts)
        #expect(await waitUntil { await disconnected.snapshot().contains(.scripts) })
    }

    @Test("Sol 4 & Opus N-1: burst of paired willApply/didApply frames delivers strictly FIFO via DispatchQueue.main")
    func burstOfPairedProfileSwitchEventsKeepsStrictFIFOOrder() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let ready = AsyncBox<ModuleIdentifier>()
        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .scripts, identity: peer, startTime: nil))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        let delivered = OSAllocatedUnfairLock<[(UInt64, UUID, ProfileSwitch.Phase, Bool)]>(initialState: [])
        let client = ModuleEventClient(
            configuration: ModuleEventClient.Configuration(
                role: .scripts,
                hostBundleIdentifier: hostID,
                hostProcessIdentifier: getpid(),
                socketPathHint: path,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                watchRunningApps: false,
                runningHosts: { [.init(processIdentifier: getpid(), bundleIdentifier: hostID, bundleURL: nil)] },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                }
            ),
            onEvent: { event, _ in
                let ranInsideUnstructuredTask = withUnsafeCurrentTask { $0 != nil }
                if case let .profileSwitch(seq, switchID, phase, _) = event {
                    delivered.withLock { $0.append((seq, switchID, phase, ranInsideUnstructuredTask)) }
                }
            }
        )
        await client.start()
        defer { Task { @MainActor in client.stop() } }
        #expect(await waitUntil { await ready.snapshot() == [.scripts] })

        var expected: [(UUID, ProfileSwitch.Phase)] = []
        for idx in 0 ..< 20 {
            let sw = ProfileSwitch(profileID: UUID(), profileName: "P\(idx)", previousProfileID: nil, previousProfileName: nil)
            expected.append((sw.switchID, .willApply))
            expected.append((sw.switchID, .didApply))
            server.send(to: .scripts) { seq in .profileSwitch(sequence: seq, switchID: sw.switchID, phase: .willApply, event: sw) }
            server.send(to: .scripts) { seq in .profileSwitch(sequence: seq, switchID: sw.switchID, phase: .didApply, event: sw) }
        }
        #expect(await waitUntil { delivered.withLock { $0.count } == 40 })
        let actual = delivered.withLock { $0 }
        #expect(actual.map(\.0) == Array(UInt64(1) ... UInt64(40)))
        #expect(actual.map(\.1) == expected.map(\.0))
        #expect(actual.map(\.2) == expected.map(\.1))
        #expect(actual.allSatisfy { !$0.3 }, "Callbacks must be dispatched directly on serial DispatchQueue.main, not unstructured Tasks")
    }

    @Test("Opus S1 & Sol: refused peer escalates backoff and scheduled retry resets only after host frame acceptance")
    func refusedPeerEscalatesBackoffAndResetsOnlyAfterHostAccepts() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let attemptTimes = OSAllocatedUnfairLock<[ContinuousClock.Instant]>(initialState: [])
        let allowPeer = OSAllocatedUnfairLock(initialState: false)
        let ready = AsyncBox<ModuleIdentifier>()

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                authenticator: { tokenData in
                    attemptTimes.withLock { $0.append(.now) }
                    guard allowPeer.withLock({ $0 }), let peer = AnchoredTeam.ofAuditToken(tokenData) else {
                        return .deny("module-disabled")
                    }
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        let received = AsyncBox<ModuleHostEvent>()
        let client = ModuleEventClient(
            configuration: ModuleEventClient.Configuration(
                role: .triggers,
                hostBundleIdentifier: hostID,
                hostProcessIdentifier: getpid(),
                socketPathHint: path,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                backoffDelays: [0.03, 0.06, 0.12, 0.80],
                acceptConfirmationSeconds: 5,
                watchRunningApps: false,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                }
            ),
            onEvent: { event, _ in Task { await received.append(event) } }
        )
        await client.start()
        defer { Task { @MainActor in client.stop() } }

        // Wait deterministically for 4 refused attempts (~0, +0.03, +0.06, +0.12 = ~0.21 s),
        // after which retryAttempt is guaranteed to schedule the 0.80 s escalated slot (Opus N-6).
        #expect(await waitUntil(timeout: .seconds(5)) { attemptTimes.withLock { $0.count >= 4 } })

        // Flip allowPeer WITHOUT calling notifyHostProcessAppeared(): the scheduled 0.80 s retry connects
        // on its own, proving backoff escalated before acceptance and host frame acceptance resets it.
        allowPeer.withLock { $0 = true }
        #expect(await waitUntil(timeout: .seconds(5)) { await ready.snapshot().count == 1 })
        let times = attemptTimes.withLock { $0 }
        try #require(times.count >= 5)
        let escalatedGap = times[4] - times[3]
        #expect(
            escalatedGap >= .milliseconds(500),
            "Expected escalated 0.80 s backoff gap before acceptance, got \(escalatedGap)"
        )

        server.send(to: .triggers) { seq in
            ModuleHostEvent.activeProfileChanged(
                sequence: seq,
                revision: 1,
                activeProfileID: UUID(),
                activeProfileName: "A",
                ownershipToken: UUID(),
                origin: .snapshot
            )
        }
        #expect(await waitUntil(timeout: .seconds(5)) { await received.snapshot().count == 1 })

        // Disconnect now -> because host frame acceptance reset backoff to 0.03 s, reconnect finishes
        // well under 0.55 s (vs >= 0.80 s if acceptance did not reset backoff).
        let disconnectAt = ContinuousClock.now
        server.disconnect(module: .triggers)
        #expect(await waitUntil(timeout: .seconds(5)) { await ready.snapshot().count == 2 })
        let reconnectDelay = ContinuousClock.now - disconnectAt
        #expect(
            reconnectDelay < .milliseconds(550),
            "Expected reset 0.03 s backoff after host acceptance (< 0.55 s), got \(reconnectDelay)"
        )
    }

    @Test("Opus S3 & Sol N6: bind retries stay capped across ensureSocketIntact and startAsync does not block MainActor")
    func socketBindFailureRetriesBoundedScheduleThenReportsUnavailable() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"

        // Block BOTH primary (Application Support/<hostID>) and fallback (temp dir) with regular files.
        let primaryBlocker = root.appending(path: hostID)
        let fallbackRoot = root.appending(path: "fb-file")
        try Data("block".utf8).write(to: primaryBlocker)
        try Data("block".utf8).write(to: fallbackRoot)

        // 1. Permanent blocker -> ensureSocketIntact during pending retry timer must NOT bypass the retry cap.
        let delays: [TimeInterval] = [0.25, 0.05, 0.05]
        let permServer = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: fallbackRoot,
                bindRetryDelays: delays,
                authenticator: { _ in .deny("unused") }
            )
        )
        #expect(!permServer.start())
        #expect(!permServer.isListening)
        for _ in 0 ..< 5 {
            #expect(await !permServer.ensureSocketIntact())
        }
        #expect(permServer.bindAttemptCount == 1, "ensureSocketIntact must not attempt extra binds while retry timer is pending")
        #expect(!permServer.isUnavailable, "ensureSocketIntact must not exhaust the retry schedule prematurely")
        #expect(await waitUntil(timeout: .seconds(2)) { permServer.isUnavailable })
        #expect(!permServer.isListening)
        #expect(await !permServer.ensureSocketIntact())
        #expect(permServer.bindAttemptCount == 1 + delays.count, "ensureSocketIntact must honor pending retry timer and never bypass bind cap")
        permServer.stop()

        // 2. Transient blocker removed mid-schedule -> startAsync() binds off MainActor and recovers cleanly.
        let transientRoot = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: transientRoot) }
        let transientBlocker = transientRoot.appending(path: hostID)
        try Data("block".utf8).write(to: transientBlocker)
        let transientFallback = transientRoot.appending(path: "fb-block")
        try Data("block".utf8).write(to: transientFallback)

        let transientServer = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: transientRoot,
                temporaryDirectory: transientFallback,
                bindRetryDelays: [0.05, 0.05, 0.05, 0.05],
                authenticator: { _ in .deny("unused") }
            )
        )
        defer { transientServer.stop() }
        // Opus N-c: hold ioQueue blocked while calling startAsync() on @MainActor to prove
        // startAsync() returns immediately without blocking on ioQueue (unlike synchronous start()).
        let ioEntered = OSAllocatedUnfairLock(initialState: false)
        let releaseIO = DispatchSemaphore(value: 0)
        let ioReleased = OSAllocatedUnfairLock(initialState: false)
        transientServer.ioQueue.async {
            ioEntered.withLock { $0 = true }
            _ = releaseIO.wait(timeout: .now() + 5)
            ioReleased.withLock { $0 = true }
        }
        #expect(await waitUntil(timeout: .seconds(1)) { ioEntered.withLock { $0 } })
        let returnedWhileIOBlocked = await MainActor.run {
            transientServer.startAsync()
            return !ioReleased.withLock { $0 }
        }
        releaseIO.signal()
        #expect(returnedWhileIOBlocked, "startAsync() must return without blocking on ioQueue")
        #expect(await waitUntil(timeout: .seconds(1)) { transientServer.bindAttemptCount >= 1 })
        try FileManager.default.removeItem(at: transientBlocker)
        #expect(await waitUntil(timeout: .seconds(2)) { transientServer.isListening })
        #expect(!transientServer.isUnavailable)
        #expect(await transientServer.ensureSocketIntact())
    }

    @Test("Opus N-a: stalled reader with partial ordinary frame still receives hostQuitting after enrollment map clears")
    func stalledReaderStillReceivesHostQuittingAfterEnrollmentMapClears() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let gen1 = ModuleEnrollmentGeneration(roleGeneration: 1, trackedPID: 100, trackedStartTime: 1000)
        let statusLock = OSAllocatedUnfairLock<[ModuleIdentifier: RoleEnrollmentStatus]>(
            initialState: [.triggers: .active(gen1)]
        )
        let ready = AsyncBox<ModuleIdentifier>()
        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { role in statusLock.withLock { $0[role] ?? .unavailable } },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen1))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        let fd = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(fd) }
        try await Task.sleep(for: .milliseconds(30))
        let readyFrame = try #require(ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())))
        _ = readyFrame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot() == [.triggers] })

        // Fill kernel send buffer with ordinary frames so an ordinary frame sits partially written behind EAGAIN.
        let padding = String(repeating: "p", count: 1000)
        for idx in 0 ..< 24 {
            server.send(to: .triggers) { seq in
                .activeProfileChanged(
                    sequence: seq,
                    revision: UInt64(idx + 1),
                    activeProfileID: UUID(),
                    activeProfileName: "\(idx)-\(padding)",
                    ownershipToken: UUID(),
                    origin: .profileApply(requestID: nil)
                )
            }
        }
        try await Task.sleep(for: .milliseconds(60))

        // Transition to quittingDrain, queue hostQuitting, and clear enrollment map in onBroadcastQueued.
        statusLock.withLock { $0[.triggers] = .quittingDrain(gen1) }
        let broadcastQueued = OSAllocatedUnfairLock(initialState: false)
        server.broadcastHostQuitting(onBroadcastQueued: {
            statusLock.withLock { $0 = [:] }
            broadcastQueued.withLock { $0 = true }
        })
        #expect(await waitUntil { broadcastQueued.withLock { $0 } })

        // Opus N-a: even an inbound client frame arriving after the enrollment map cleared must not
        // close the connection ahead of flushing the queued hostQuitting notice.
        let lateInbound = try #require(ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())))
        _ = lateInbound.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        try await Task.sleep(for: .milliseconds(30))

        // Now drain the client socket: resumed writeSource must finish the partial ordinary frame and flush hostQuitting!
        var accumulated = Data()
        var scratch = [UInt8](repeating: 0, count: 4096)
        var sawHostQuitting = false
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let n = Darwin.read(fd, &scratch, scratch.count)
            if n > 0 {
                accumulated.append(contentsOf: scratch[0 ..< n])
                for line in accumulated.split(separator: 0x0A) {
                    if let event = ModuleEventFraming.decodeHostEvent(from: Data(line)),
                       case .hostQuitting = event
                    {
                        sawHostQuitting = true
                    }
                }
                if sawHostQuitting { break }
            } else if n == 0 {
                break
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                try await Task.sleep(for: .milliseconds(10))
            } else {
                break
            }
        }
        #expect(sawHostQuitting, "Stalled reader with partial ordinary frame must still receive hostQuitting after map clears")
    }

    @Test("Opus N7: cancelEpisode client frame is accepted only from Triggers peer")
    func cancelEpisodeAcceptedOnlyFromTriggersPeer() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let cancelled = AsyncBox<String>()
        let ready = AsyncBox<ModuleIdentifier>()
        let authRole = OSAllocatedUnfairLock<ModuleIdentifier>(initialState: .triggers)

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: authRole.withLock { $0 }, identity: peer, startTime: nil))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } },
            onCancelEpisode: { episode in Task { await cancelled.append(episode) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        let triggersFD = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(triggersFD) }
        try await Task.sleep(for: .milliseconds(30))
        let readyTriggers = try #require(ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())))
        _ = readyTriggers.withUnsafeBytes { Darwin.write(triggersFD, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot() == [.triggers] })

        let cancelFrame = try #require(ModuleEventFraming.encode(.cancelEpisode(episodeID: "ep-1")))
        _ = cancelFrame.withUnsafeBytes { Darwin.write(triggersFD, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await cancelled.snapshot() == ["ep-1"] })

        // Non-Triggers role sending cancelEpisode is rejected and closed without invoking onCancelEpisode.
        authRole.withLock { $0 = .scripts }
        let scriptsFD = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(scriptsFD) }
        try await Task.sleep(for: .milliseconds(30))
        let readyScripts = try #require(ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID())))
        _ = readyScripts.withUnsafeBytes { Darwin.write(scriptsFD, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot().count == 2 })

        let forbiddenFrame = try #require(ModuleEventFraming.encode(.cancelEpisode(episodeID: "ep-forged")))
        _ = forbiddenFrame.withUnsafeBytes { Darwin.write(scriptsFD, $0.baseAddress, $0.count) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(await cancelled.snapshot() == ["ep-1"])
    }

    @Test("Opus N-2: broadcastHostQuitting delivers exactly one notice to eligible peers and closes stale peers with zero bytes")
    func broadcastHostQuittingDeliversOnceOnlyToEligiblePeersAndClosesStalePeers() async throws {
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"

        let genScripts = ModuleEnrollmentGeneration(roleGeneration: 10, trackedPID: 1001, trackedStartTime: 10_000)
        let genTriggers = ModuleEnrollmentGeneration(roleGeneration: 20, trackedPID: 1002, trackedStartTime: 20_000)
        let statuses = OSAllocatedUnfairLock<[ModuleIdentifier: RoleEnrollmentStatus]>(
            initialState: [
                .scripts: .active(genScripts),
                .triggers: .active(genTriggers),
            ]
        )
        let nextAuth = OSAllocatedUnfairLock<(ModuleIdentifier, ModuleEnrollmentGeneration)>(initialState: (.scripts, genScripts))
        let ready = AsyncBox<ModuleIdentifier>()
        let disconnected = AsyncBox<ModuleIdentifier>()

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { role in statuses.withLock { $0[role] ?? .unavailable } },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    let (role, gen) = nextAuth.withLock { $0 }
                    return .allow(.init(role: role, identity: peer, startTime: nil, enrollmentGeneration: gen))
                }
            ),
            onPeerReady: { role, _, _ in Task { await ready.append(role) } },
            onPeerDisconnected: { role, _ in Task { await disconnected.append(role) } }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        // Connect eligible .scripts peer.
        let scriptsFD = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(scriptsFD) }
        try await Task.sleep(for: .milliseconds(30))
        let readyScripts = try #require(ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID())))
        _ = readyScripts.withUnsafeBytes { Darwin.write(scriptsFD, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot() == [.scripts] })

        // Connect .triggers peer, then mark .triggers stale (.unavailable) while .scripts enters .quittingDrain.
        nextAuth.withLock { $0 = (.triggers, genTriggers) }
        let triggersFD = try #require(ModuleEventSocketOps.connectNonBlocking(to: path))
        defer { Darwin.close(triggersFD) }
        try await Task.sleep(for: .milliseconds(30))
        let readyTriggers = try #require(ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())))
        _ = readyTriggers.withUnsafeBytes { Darwin.write(triggersFD, $0.baseAddress, $0.count) }
        #expect(await waitUntil { await ready.snapshot().count == 2 })

        statuses.withLock {
            $0[.scripts] = .quittingDrain(genScripts)
            $0[.triggers] = .unavailable
        }

        // Call broadcastHostQuitting TWICE: first must choose eligibility BEFORE setting isQuitting = true,
        // closing stale .triggers with 0 bytes and notifying .scripts once; second must be a no-op!
        let firstQueued = OSAllocatedUnfairLock(initialState: false)
        let secondQueued = OSAllocatedUnfairLock(initialState: false)
        server.broadcastHostQuitting { firstQueued.withLock { $0 = true } }
        #expect(await waitUntil { firstQueued.withLock { $0 } })
        server.broadcastHostQuitting { secondQueued.withLock { $0 = true } }
        #expect(await waitUntil { secondQueued.withLock { $0 } })
        try await Task.sleep(for: .milliseconds(60))

        // 1. Stale .triggers peer must be closed with ZERO hostQuitting bytes!
        #expect(await waitUntil { await disconnected.snapshot().contains(.triggers) })
        var triggersData = Data()
        var triggersSawEOF = false
        var scratch = [UInt8](repeating: 0, count: 4096)
        let triggersDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < triggersDeadline {
            let n = Darwin.read(triggersFD, &scratch, scratch.count)
            if n > 0 {
                triggersData.append(contentsOf: scratch[0 ..< n])
            } else if n == 0 {
                triggersSawEOF = true
                break
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                try await Task.sleep(for: .milliseconds(10))
            } else {
                break
            }
        }
        #expect(triggersSawEOF, "Stale peer must be closed by broadcastHostQuitting")
        #expect(triggersData.isEmpty, "Stale peer must receive zero bytes from broadcastHostQuitting, got \(triggersData.count)")

        // 2. Eligible .scripts peer must receive EXACTLY ONE hostQuitting frame (repeat broadcast ignored!).
        server.stop()
        var scriptsData = Data()
        let scriptsDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < scriptsDeadline {
            let n = Darwin.read(scriptsFD, &scratch, scratch.count)
            if n > 0 {
                scriptsData.append(contentsOf: scratch[0 ..< n])
            } else if n == 0 {
                break
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                try await Task.sleep(for: .milliseconds(10))
            } else {
                break
            }
        }
        let scriptsEvents = scriptsData
            .split(separator: 0x0A)
            .compactMap { ModuleEventFraming.decodeHostEvent(from: Data($0)) }
        #expect(scriptsEvents.count == 1, "Repeat broadcastHostQuitting must send exactly one notice, got \(scriptsEvents.count)")
        if let only = scriptsEvents.first {
            if case .hostQuitting = only {} else {
                Issue.record("Expected .hostQuitting, got \(only)")
            }
        }
    }
}
