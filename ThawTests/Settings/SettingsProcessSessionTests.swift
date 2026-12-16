//
//  SettingsProcessSessionTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The settings process's end of the link, with the app's end played by pipes in this process
/// and the pane saved to a throwaway defaults suite.
@Suite("Settings process session", .serialized, .scratchDefaults)
@MainActor
final class SettingsProcessSessionTests {
    private final class Calls {
        var reloads = 0
        var shows = 0
        var terminations = 0
        var closes = 0
        var windowShows = [String]()
    }

    private let calls = Calls()
    private let general = GeneralSettings()
    private let toProcess = Pipe()
    private let fromProcess = Pipe()
    private var appReceived = [SettingsLinkMessage]()
    private var appEnd: SettingsLinkEndpoint?

    isolated deinit {
        appEnd?.close()
    }

    /// What reached the app, leaving out the notices any defaults write in the test process sends.
    private var appMessages: [SettingsLinkMessage] {
        appReceived.filter { $0 != .settingsChanged }
    }

    private func makeSession(
        _ navigation: AppNavigationState,
        handOverTimeout: Duration = .seconds(30),
        settingsShown: Bool = true,
        settingsFrame: CGRect? = nil
    ) -> SettingsProcessSession {
        let (calls, general) = (calls, general)
        return SettingsProcessSession(
            navigationState: navigation,
            side: SettingsProcessSession.ProcessSide(
                reloadSettings: { calls.reloads += 1 },
                showSettings: { calls.shows += 1 },
                terminate: { calls.terminations += 1 },
                showWindow: { calls.windowShows.append($0) },
                settingsFrame: { settingsFrame },
                isSettingsShown: { settingsShown },
                isSimpleMode: { general.simpleMode }
            ),
            handOverTimeout: handOverTimeout
        )
    }

    private func start(_ session: SettingsProcessSession) {
        let calls = calls
        session.start(
            input: toProcess.fileHandleForReading,
            output: fromProcess.fileHandleForWriting,
            onClose: { calls.closes += 1 }
        )
        appEnd = SettingsLinkEndpoint(
            input: fromProcess.fileHandleForReading,
            output: toProcess.fileHandleForWriting,
            onMessage: { [weak self] in self?.appReceived.append($0) }
        )
    }

    @Test("The launch argument picks the pane, and a name that isn't a pane is ignored")
    func launchPane() {
        let navigation = AppNavigationState()
        let session = makeSession(navigation)
        session.selectLaunchPane(in: ["Rebrab", "--settings", "Privacy"])
        #expect(navigation.settingsNavigationIdentifier == .privacy)
        session.selectLaunchPane(in: ["Rebrab", "--settings", "Nowhere"])
        session.selectLaunchPane(in: ["Rebrab"])
        #expect(navigation.settingsNavigationIdentifier == .privacy)
    }

    @Test("Each pane shown here is reported to the app")
    func panesAreReported() async {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .general
        let session = makeSession(navigation)
        start(session)
        #expect(await settingsLinkWait { appMessages.contains(.pageChanged(pane: "General")) })
        navigation.settingsNavigationIdentifier = .about
        #expect(await settingsLinkWait { appMessages.contains(.pageChanged(pane: "About")) })
        #expect(calls.terminations == 0)
    }

    @Test("A pane that needs the app goes to the app with the window's place, and this process closes once the app's window is up")
    func appPaneHandsOver() async {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .general
        let frame = CGRect(x: 451, y: 165, width: 1018, height: 720)
        let session = makeSession(navigation, settingsFrame: frame)
        start(session)
        navigation.settingsNavigationIdentifier = .menuBarLayout
        #expect(await settingsLinkWait { appMessages.contains(.openInApp(pane: "Menu Bar Layout", frame: frame)) })
        #expect(session.isClosingItself)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(calls.terminations == 0, "The window stays up until the app's is")
        appEnd?.send(.shownInApp)
        appEnd?.send(.shownInApp)
        #expect(await settingsLinkWait { calls.terminations == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(calls.terminations == 1, "It closes once")
        session.willTerminate(hasOpenWindow: true)
        session.disconnectForTermination()
        #expect(await settingsLinkWait { appEnd?.isOpen == false })
        #expect(calls.closes == 1)
        #expect(!appMessages.contains(.quit), "Closing itself is not the user's Quit")
    }

    @Test("Settings search keeps Weather network access in Privacy and hands the exact Notch row to the app")
    func searchHandOver() async throws {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .general
        let session = makeSession(navigation)
        start(session)
        #expect(await settingsLinkWait { appMessages.contains(.pageChanged(pane: "General")) })
        let model = SearchModel()
        model.searchText = "Weather network"
        try #require(model.openResult("privacy.notchNetwork.weather", in: navigation))
        #expect(await settingsLinkWait { appMessages.contains(.pageChanged(pane: "Privacy")) })
        #expect(!session.isClosingItself)
        #expect(navigation.requestedSettingsRow == "privacy.notchNetwork.weather")

        model.searchText = "Clipboard shortcut timeout"
        try #require(model.openResult("notch.clipboardHold", in: navigation))
        let handOver = SettingsLinkMessage.openInApp(pane: "Notch", row: "notch.clipboardHold")
        #expect(await settingsLinkWait { appMessages.contains(handOver) })
        let message = try #require(appMessages.first { $0 == handOver })
        let endpoint = try #require(appEnd)
        let appState = AppState()
        var side = appState.settingsProcessAppSide()
        var opened = [ThawWindowIdentifier]()
        side.openInApp = { pane in appState.openSettingsInApp(pane: pane) { opened.append($0) } }
        let host = SettingsProcessHost(app: side)
        host.receiveActive(message, from: endpoint, generation: 0)
        #expect(opened == [.settings])
        #expect(appState.navigationState.settingsNavigationIdentifier == .notch)
        #expect(appState.navigationState.requestedSettingsSection == "Opening and closing")
        #expect(appState.navigationState.requestedSettingsRow == "notch.clipboardHold")

        appState.navigationState.requestedSettingsRow = nil
        host.receiveActive(.openInApp(pane: "Notch", row: "privacy.notchNetwork.weather"), from: endpoint, generation: 0)
        #expect(appState.navigationState.requestedSettingsRow == nil)
        #expect(appState.navigationState.settingsNavigationIdentifier == .notch)
        appEnd?.send(.shownInApp)
        #expect(await settingsLinkWait { calls.terminations == 1 })
    }

    @Test("Simple Mode turned on here goes to the app, which reads the settings before it opens its window")
    func simpleModeHandsOver() async throws {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .general
        let frame = CGRect(x: 305, y: 329, width: 804, height: 600)
        let session = makeSession(navigation, settingsFrame: frame)
        start(session)
        #expect(await settingsLinkWait { appMessages.contains(.pageChanged(pane: "General")) })
        general.simpleMode = true
        let handOver = SettingsLinkMessage.openInApp(pane: "General", frame: frame)
        #expect(await settingsLinkWait { appMessages.contains(handOver) })
        #expect(session.isClosingItself)
        let opened = try #require(appReceived.firstIndex(of: handOver))
        #expect(appReceived[..<opened].last == .settingsChanged)
    }

    @Test("In Simple Mode with only What's New open, nothing is handed to the app")
    func whatsNewAloneKeepsSimpleMode() async {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .general
        general.simpleMode = true
        let session = makeSession(navigation, settingsShown: false)
        start(session)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(!appMessages.contains { if case .openInApp = $0 { true } else { false } })
        #expect(!session.isClosingItself)
    }

    @Test("The app's messages show the window and reload settings")
    func appMessagesAreHandled() async {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .general
        let session = makeSession(navigation)
        start(session)
        for message: SettingsLinkMessage in [
            .show(pane: "About"), .show(pane: nil), .settingsChanged,
            .openInApp(pane: "General"), .pageChanged(pane: "General"), .quit, .shownInApp,
        ] {
            appEnd?.send(message)
        }
        #expect(await settingsLinkWait { calls.shows == 2 && calls.reloads > 0 })
        #expect(navigation.settingsNavigationIdentifier == .about)
        #expect(calls.terminations == 0)
    }

    @Test("Asked for a window of its own, the process shows it and leaves the Settings pane alone")
    func windowTargetsAreShown() async {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .about
        let session = makeSession(navigation)
        start(session)
        for target in [SettingsProcessRoute.whatsNew, SettingsProcessRoute.permissions, SettingsProcessRoute.welcomeAgain] {
            appEnd?.send(.show(pane: target))
        }
        #expect(await settingsLinkWait { calls.windowShows.count == 3 })
        #expect(calls.windowShows == [SettingsProcessRoute.whatsNew, SettingsProcessRoute.permissions, SettingsProcessRoute.welcomeAgain])
        #expect(calls.shows == 0)
        #expect(navigation.settingsNavigationIdentifier == .about)
    }

    @Test("With only What's New open, a last pane that needs the app isn't handed to it")
    func whatsNewAloneKeepsAnAppPane() async {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .menuBarLayout
        let session = makeSession(navigation, settingsShown: false)
        start(session)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(!appMessages.contains(.openInApp(pane: "Menu Bar Layout")))
        #expect(!session.isClosingItself)
    }

    @Test("A hand-over the app never confirms still closes this process after the timeout")
    func unconfirmedHandOverTimesOut() async {
        let navigation = AppNavigationState()
        navigation.settingsNavigationIdentifier = .general
        let session = makeSession(navigation, handOverTimeout: .milliseconds(50))
        start(session)
        navigation.settingsNavigationIdentifier = .menuBarLayout
        #expect(await settingsLinkWait { calls.terminations == 1 })
        appEnd?.send(.shownInApp)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(calls.terminations == 1)
    }

    @Test("Quit with a window open quits the app too; without one it doesn't")
    func quitFollowsOpenWindows() async {
        let navigation = AppNavigationState()
        let session = makeSession(navigation)
        start(session)
        session.willTerminate(hasOpenWindow: false)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!appMessages.contains(.quit))
        session.willTerminate(hasOpenWindow: true)
        session.disconnectForTermination()
        session.disconnectForTermination()
        #expect(await settingsLinkWait { appMessages.contains(.quit) })
        #expect(await settingsLinkWait { appEnd?.isOpen == false })
        #expect(calls.closes == 1)
    }

    @Test("A change to a shared store is sent to the app")
    func sendReachesTheApp() async {
        let session = makeSession(AppNavigationState())
        start(session)
        session.send(.storeChanged(store: "profiles"))
        #expect(await settingsLinkWait { appMessages.contains(.storeChanged(store: "profiles")) })
    }

    @Test("The app closing its end ends the session")
    func appCloseEndsSession() async throws {
        let session = makeSession(AppNavigationState())
        start(session)
        appEnd?.close()
        try toProcess.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.closes == 1 })
        _ = session
    }
}
