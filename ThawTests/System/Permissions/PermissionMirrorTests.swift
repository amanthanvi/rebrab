//
//  PermissionMirrorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import Testing
@testable import Thaw
import ThawCapture

/// The settings process shows the app's reads of Accessibility and Screen Recording, never its own (ONB-016, T6): one
/// writer per grant. The app's side has a watch with fake reads; the link is run by hand, app feature to child feature.
@MainActor
@Suite("Permission mirror", .serialized, .scratchDefaults)
struct PermissionMirrorTests {
    @Test("The status topic carries both grants and the notices, and the settings process takes them")
    func roundTrip() throws {
        let link = Link(appTrusted: true)
        link.app.watch.readNow(screenRecordingWhileUngranted: true, cause: "test")
        try link.send()
        #expect(link.child.accessibility.hasPermission)
        #expect(link.child.statusForSettings == link.app.statusForSettings)

        link.reads.trusted = false
        link.app.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        try link.send()
        #expect(!link.child.accessibility.hasPermission)
        #expect(link.child.notices == PermissionNotices(accessibilityLost: true))
    }

    @Test("Back from a Grant: the settings process coming to the front has the app read, and its row follows, with no read of its own")
    func grantThenActivation() async throws {
        let link = Link(appTrusted: false)
        try link.send()
        #expect(!link.child.accessibility.hasPermission)
        let seedReads = link.childReads.count
        // The Grant was pressed there and answered in System Settings: macOS now trusts the bundle.
        link.reads.trusted = true
        link.childCenter.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        for _ in 0 ..< 100 where link.asks == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(link.asks == 1, "coming to the front asks the app to read")
        #expect(link.child.accessibility.hasPermission)
        // The asynchronous refresh, which an async context picks: it may also run a permission's probe, and still reads
        // nothing of the system here.
        await link.child.accessibility.refreshStatus()
        await link.child.screenRecording.refreshStatus()
        #expect(link.child.accessibility.hasPermission, "its own check reads the mirror")
        #expect(link.childReads.count == seedReads, "no system read in the settings process after its seed")
    }

    @Test("The settings process's checks read the mirror, whatever this process's own trust is", arguments: [true, false])
    func checksReadTheMirror(appGranted: Bool) {
        // Both values: the test host may or may not be trusted, and a check that read the system instead of the mirror
        // gets one of the two wrong either way.
        let seed = PermissionWatch.Read(accessibility: { appGranted }, screenRecordingPreflight: { appGranted })
        let permissions = AppPermissions.mirroringApp(PermissionMirror(seed: seed, center: NotificationCenter()) {})
        defer { permissions.stopAllChecks() }
        permissions.accessibility.refreshStatus()
        permissions.screenRecording.refreshStatus()
        #expect(permissions.accessibility.hasPermission == appGranted)
        #expect(permissions.screenRecording.hasPermission == appGranted)
    }

    @Test("Both sides of the link carry the topic and the read-now command")
    func registered() {
        let appState = AppState()
        #expect(SettingsLinkFeatures.app(appState).contains { $0.statuses[PermissionsLink.status] != nil && $0.commands[PermissionsLink.readNow] != nil })
        #expect(SettingsLinkFeatures.child(appState).contains { $0.statuses[PermissionsLink.status] != nil })
    }

    @Test("ThawCapture's cache in the settings process follows the app's Screen Recording")
    func captureCacheFollows() {
        let before = ScreenCapture.hasCachedScreenRecordingPermission
        defer { ScreenCapture.adoptCachedScreenRecordingPermission(before) }
        let link = Link(appTrusted: true)
        for granted in [true, false, true] {
            link.child.adoptAppStatus(.init(accessibility: true, screenRecording: granted, notices: .init()))
            #expect(ScreenCapture.hasCachedScreenRecordingPermission == granted)
            #expect(link.child.screenRecording.hasPermission == granted)
        }
    }

    @Test("Settings child mirrors picked-file grants, forwards requests blocked during reset, and stops active scopes on revoke")
    func settingsChildMirrorsPickedFileGrantsAndForwardsRequestsBlockedDuringReset() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("perm-mirror-\(UUID().uuidString)", isDirectory: true)
        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        let homeDir = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaultsSuite = ScratchDefaults.name("PermMirrorMechanism")
        let scratchDefaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { ScratchDefaults.remove(defaultsSuite) }

        let mechanism = MenuBarMechanism(
            testing: MenuBarController(
                stateDirectory: stateDir,
                journalURL: root.appendingPathComponent("journal.json"),
                preferences: InMemoryPreferences(),
                home: homeDir.path,
                lock: MechanismLock.at(root.appendingPathComponent("mechanism.lock")),
                requiresGrants: false,
                hasFullDiskAccess: { false }
            ),
            modeDefaults: scratchDefaults
        )
        let session = MenuBarControlSession(mechanism: mechanism)
        var requestedTargets: [GrantTarget] = []
        let stub = PermissionStub(check: { false }, request: { _ in })
        let app = AppPermissions(
            accessibility: AccessibilityPermission(stub: stub),
            screenRecording: ScreenRecordingPermission(stub: stub),
            fullDiskAccess: FullDiskAccessPermission(stub: stub),
            controlCenterAppList: ControlCenterAppListPermission(stub: stub)
        )
        app.stopAllChecks()

        let appFeature = PermissionsLink.app(app, mechanism: mechanism, session: session) { target in
            requestedTargets.append(target)
            return true
        }
        let handler = try #require(appFeature.requests[PermissionsLink.requestGrant])
        let tablePayload = try #require(SettingsLinkPayload.encode(GrantTarget.table))

        // Allowed when idle and not resetting permissions.
        let allowedData = try await handler(tablePayload)
        let allowedAnswer = try #require(SettingsLinkPayload.decode(PermissionsLink.GrantAnswer.self, from: allowedData))
        #expect(allowedAnswer.granted)
        #expect(requestedTargets == [.table])

        // Refused while an exclusive maintenance operation is active.
        #expect(session.beginExclusiveOperation(.resettingPermissions))
        let blockedByOpData = try await handler(tablePayload)
        let blockedByOp = try #require(SettingsLinkPayload.decode(PermissionsLink.GrantAnswer.self, from: blockedByOpData))
        #expect(!blockedByOp.granted)
        #expect(requestedTargets == [.table])
        session.endExclusiveOperation(.resettingPermissions)

        // Refused even after exclusive gate releases when `.resettingPermissions` stand-down remains active (post-TCC failure).
        mechanism.standDown(cause: .resettingPermissions, reason: "Resetting")
        #expect(!mechanism.canRequestGrant(exclusiveOperation: session.activeExclusiveOperation))
        let blockedByStandDownData = try await handler(tablePayload)
        let blockedByStandDown = try #require(SettingsLinkPayload.decode(PermissionsLink.GrantAnswer.self, from: blockedByStandDownData))
        #expect(!blockedByStandDown.granted)
        #expect(requestedTargets == [.table])

        // Child mirrors picked-file grants without touching GrantStore, forwards requests, and stops active scopes on revoke.
        var forwardedTargets: [GrantTarget] = []
        let childMirror = PermissionMirror(
            seed: PermissionWatch.Read(accessibility: { false }, screenRecordingPreflight: { false }),
            center: NotificationCenter()
        ) {}
        let child = AppPermissions.mirroringApp(childMirror) { target, completion in
            forwardedTargets.append(target)
            completion(true, true)
        }
        defer { child.stopAllChecks() }

        var stoppedScopes = 0
        child.adoptAppStatus(
            PermissionsLink.Status(accessibility: true, screenRecording: false, layoutTableGrant: true, controlCenterGrant: true, notices: .init()),
            stopActiveScopes: { stoppedScopes += 1 }
        )
        #expect(child.fullDiskAccess.hasPermission)
        #expect(child.controlCenterAppList.hasPermission)
        #expect(stoppedScopes == 0)

        child.adoptAppStatus(
            PermissionsLink.Status(accessibility: true, screenRecording: false, layoutTableGrant: false, controlCenterGrant: false, notices: .init()),
            stopActiveScopes: { stoppedScopes += 1 }
        )
        #expect(!child.fullDiskAccess.hasPermission)
        #expect(!child.controlCenterAppList.hasPermission)
        #expect(stoppedScopes == 1, "revoked picked-file grant transition must stop any active child scopes")

        child.fullDiskAccess.performRequest()
        child.controlCenterAppList.performRequest()
        #expect(forwardedTargets == [.table, .tracked])
    }

    @Test("Settings child mechanism never activates GrantStore, Layout/Options forward through the mirror, and revocation stops scopes even with FDA on")
    func settingsChildMechanismAndLayoutNeverTouchGrantStoreAndStopScopesWithFDAOn() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("child-perm-boundary-\(UUID().uuidString)", isDirectory: true)
        let scratchSupport = root.appendingPathComponent("support", isDirectory: true)
        let homeDir = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaultsSuite = ScratchDefaults.name("ChildPermBoundary")
        let scratchDefaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { ScratchDefaults.remove(defaultsSuite) }

        // 1. Mechanism boundary: rooted strictly in scratchSupport (never ~/Library/Application Support) with fake picker and fixed FDA.
        let childMechanism = MenuBarMechanism(
            environment: [:],
            isSettingsProcess: true,
            supportDirectory: scratchSupport,
            modeDefaults: scratchDefaults,
            hasFullDiskAccess: { false }
        )
        try #require(!childMechanism.isLiveSystemAllowed, "Settings child must never enable live system mechanism")
        try #require(!childMechanism.isHidingAllowed, "Settings child must never enable hiding")
        var pickerCalled = false
        let fakePicker: @MainActor (GrantTarget, GrantStore, () -> Bool) throws -> URL = { _, _, _ in
            pickerCalled = true
            Issue.record("picker must never be reached in Settings child")
            throw GrantError.cancelled
        }
        #expect(childMechanism.grantState(.table) == .missing)
        #expect(childMechanism.grantState(.tracked) == .missing)
        let tableGranted = childMechanism.requestGrant(.table, exclusiveOperation: { nil }, runPicker: fakePicker)
        let trackedGranted = childMechanism.requestGrant(.tracked, exclusiveOperation: { nil }, runPicker: fakePicker)
        #expect(!tableGranted)
        #expect(!trackedGranted)
        #expect(!pickerCalled)
        #expect(!FileManager.default.fileExists(atPath: childMechanism.control.grants.fileURL.path))

        // 2. Behavioral Layout/Options view-action wiring and live pipe-backed session/remote mount guard.
        let childAppState = AppState()
        childAppState.permissions.stopAllChecks()
        let navigation = childAppState.navigationState
        navigation.settingsNavigationIdentifier = .general

        let toChild = Pipe()
        let fromChild = Pipe()
        var appReceived: [SettingsLinkMessage] = []
        let appEnd = SettingsLinkEndpoint(
            input: fromChild.fileHandleForReading,
            output: toChild.fileHandleForWriting,
            onMessage: { appReceived.append($0) }
        )
        defer { appEnd.close() }
        let session = SettingsProcessSession(
            navigationState: navigation,
            side: SettingsProcessSession.ProcessSide(
                reloadSettings: {},
                showSettings: {},
                terminate: {},
                isSettingsShown: { true },
                isSimpleMode: { false }
            )
        )
        session.start(input: toChild.fileHandleForReading, output: fromChild.fileHandleForWriting, onClose: {})
        #expect(await settingsLinkWait { appReceived.contains(.pageChanged(pane: SettingsNavigationIdentifier.general.rawValue)) })

        var forwardedTargets: [GrantTarget] = []
        let childMirror = PermissionMirror(
            seed: .init(accessibility: { false }, screenRecordingPreflight: { false }),
            center: NotificationCenter()
        ) {}
        let childPermissions = AppPermissions.mirroringApp(childMirror) { target, completion in
            forwardedTargets.append(target)
            completion(true, true)
        }
        defer { childPermissions.stopAllChecks() }

        // Drive the REAL MenuBarControlStatus production view action bindings (Table pill + Tracked grant action)
        // on the live mirrored child fixture while observing the local grants.plist store boundary.
        scratchDefaults.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        var fileAccessChanges = 0
        let statusView = MenuBarControlStatus(
            isHidingUnavailable: false,
            permissionsOverride: childPermissions,
            mechanismOverride: childMechanism,
            onFileAccessDidChangeOverride: { fileAccessChanges += 1 }
        )
        let tablePill = try #require(statusView.tableGrantPill, "Table grant warning pill must show when mirrored grant is missing")
        tablePill.action()
        #expect(MenuBarControlStatus.shouldNeedTrackedGrant(permissions: childPermissions, mechanism: childMechanism))
        statusView.trackedGrantAction()
        #expect(forwardedTargets == [.table, .tracked], "MenuBarControlStatus Table and Tracked actions must forward through the host mirror")
        #expect(fileAccessChanges == 2)
        #expect(!FileManager.default.fileExists(atPath: childMechanism.control.grants.fileURL.path))

        // Drive the REAL SettingsView.menuBarLayoutPane call site in Settings child mode (without mutating
        // process-wide SettingsRemote.current across awaits): navigating to Layout hands off over the pipe
        // and NEVER mounts MenuBarLayoutSettingsPane in the child.
        navigation.settingsNavigationIdentifier = .menuBarLayout
        let childSettingsView = SettingsView(
            appState: childAppState,
            navigationState: navigation,
            generalSettings: childAppState.settings.general
        )
        var layoutMountedInChild = false
        _ = childSettingsView.menuBarLayoutPane(hasSettingsRemote: true, onLayoutMounted: { layoutMountedInChild = true })
        #expect(!layoutMountedInChild, "SettingsView must not mount MenuBarLayoutSettingsPane while a Settings remote is active")
        #expect(!SettingsView.mountsLayoutPane(isSettingsProcess: true, hasSettingsRemote: false))
        #expect(SettingsView.mountsLayoutPane(isSettingsProcess: false, hasSettingsRemote: false))

        #expect(await settingsLinkWait {
            appReceived.contains {
                if case let .openInApp(pane, _, _) = $0 { return pane == SettingsNavigationIdentifier.menuBarLayout.rawValue }
                return false
            }
        })
        #expect(session.isClosingItself)
        #expect(!FileManager.default.fileExists(atPath: childMechanism.control.grants.fileURL.path))

        // Host mode (`hasSettingsRemote: false`) allows SettingsView's real pane call site to mount Layout.
        var layoutMountedInHost = false
        _ = childSettingsView.menuBarLayoutPane(hasSettingsRemote: false, onLayoutMounted: { layoutMountedInHost = true })
        #expect(layoutMountedInHost, "SettingsView mounts MenuBarLayoutSettingsPane in the host app")

        // 3. Even when Full Disk Access keeps both grant flags true, bumping grantsRevocationGeneration stops active child scopes.
        var stoppedScopes = 0
        childPermissions.adoptAppStatus(
            PermissionsLink.Status(
                accessibility: true,
                screenRecording: true,
                layoutTableGrant: true,
                controlCenterGrant: true,
                grantsRevocationGeneration: 0,
                notices: .init()
            ),
            stopActiveScopes: { stoppedScopes += 1 }
        )
        #expect(!MenuBarControlStatus.shouldShowTableGrantWarning(permissions: childPermissions, mechanism: childMechanism))
        #expect(!MenuBarControlStatus.shouldNeedTrackedGrant(permissions: childPermissions, mechanism: childMechanism))
        #expect(stoppedScopes == 0)

        childPermissions.adoptAppStatus(
            PermissionsLink.Status(
                accessibility: true,
                screenRecording: true,
                layoutTableGrant: true,
                controlCenterGrant: true,
                grantsRevocationGeneration: 1,
                notices: .init()
            ),
            stopActiveScopes: { stoppedScopes += 1 }
        )
        #expect(stoppedScopes == 1, "revocation generation bump must stop child scopes even when FDA keeps both grants true")
    }
}

@MainActor
private final class Reads {
    var trusted: Bool
    var count = 0

    init(trusted: Bool) {
        self.trusted = trusted
    }
}

@MainActor
private final class Relay {
    var ask: () -> Void = {}
}

/// The app's permissions and the settings process's, joined as SettingsLinkFeatures joins them.
@MainActor
private final class Link {
    let reads: Reads
    let childReads: Reads
    let childCenter: NotificationCenter
    let app: AppPermissions
    let child: AppPermissions
    private(set) var asks = 0
    private let appFeature: SettingsAppFeature
    private let childFeature: SettingsChildFeature

    init(appTrusted: Bool) {
        let reads = Reads(trusted: appTrusted), childReads = Reads(trusted: false), childCenter = NotificationCenter()
        let relay = Relay()
        let stub = PermissionStub(check: { false }, request: { _ in })
        let app = AppPermissions(
            accessibility: AccessibilityPermission(stub: stub),
            screenRecording: ScreenRecordingPermission(stub: stub),
            fullDiskAccess: FullDiskAccessPermission(stub: stub),
            controlCenterAppList: ControlCenterAppListPermission(stub: stub)
        )
        app.stopAllChecks()
        app.watch = PermissionWatch(
            permissions: app,
            read: .init(accessibility: { reads.trusted }, screenRecordingPreflight: { false }),
            capture: .init(adoptCache: { _ in }, notePreflightSeenTrue: {}, retireAll: {}),
            sleep: { _ in },
            trustChanged: { /* The app's count stays untouched by a test. */ }
        )
        let seed = PermissionWatch.Read(
            accessibility: {
                childReads.count += 1
                return false
            },
            screenRecordingPreflight: {
                childReads.count += 1
                return false
            }
        )
        let child = AppPermissions.mirroringApp(PermissionMirror(seed: seed, center: childCenter) { relay.ask() })
        child.stopAllChecks()
        self.reads = reads
        self.childReads = childReads
        self.childCenter = childCenter
        self.app = app
        self.child = child
        appFeature = PermissionsLink.app(app)
        childFeature = PermissionsLink.child(child)
        relay.ask = { [weak self] in self?.askApp() }
    }

    /// What the app sends now, delivered to the settings process.
    func send() throws {
        let payload = try #require(appFeature.statuses[PermissionsLink.status]?())
        // Unwrapped first: calling #require's result directly crashes Swift 6.4.2's type checker (recordArgumentList).
        let adopt = try #require(childFeature.statuses[PermissionsLink.status])
        adopt(payload)
    }

    private func askApp() {
        asks += 1
        appFeature.commands[PermissionsLink.readNow]?(Data())
        try? send()
    }
}
