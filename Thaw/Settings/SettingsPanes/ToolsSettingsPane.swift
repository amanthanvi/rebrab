//
//  ToolsSettingsPane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawCapture
import ThawUI

struct ToolsSettingsPane: View {
    @Environment(AppState.self) private var appState
    @Bindable var settings: ToolsSettings
    /// How the page reaches the running app from its settings process. Nil in the app, where it acts itself.
    var remote = SettingsRemote.current

    @State private var currentLogFileName: String?
    @State private var pendingAction: MaintenanceToolAction?
    @State private var isBusy = false
    @State private var confirmsVisibilityRecovery = false
    @AppStorage(OwnerHealthMonitor.restartsUnresponsiveMenuBarKey) private var restartsUnresponsiveMenuBar = false
    @State private var statusMessage: String?
    /// The tool whose row shows statusMessage, so a result reads beside
    /// the button that produced it rather than at the foot of the page.
    @State private var statusAction: MaintenanceToolAction?
    @State private var errorMessage: String?
    @State private var failedAction: MaintenanceToolAction?
    // The backups list reloads on this rather than watching the folder: a rebuild and a restore are the
    // only things on this pane that write a backup.
    @State private var tab = TroubleshootingTab.diagnostics
    /// Bumped after a tool that saves a layout backup, so the list reloads.
    @State private var backupsRefresh = 0

    var body: some View {
        ThawForm {
            // Diagnostics first, then tools that delete or reset something, with a full reset last.
            SettingsPaneTabs(
                selection: $tab,
                tabs: TroubleshootingTab.allCases,
                tabForSection: TroubleshootingTab.init(section:)
            )
            switch tab {
            case .diagnostics:
                diagnosticsTab
            case .repair:
                repairTab
            case .reset:
                resetTab
            }
        }
        .disabled(isBusy)
        .task(id: settings.enableDiagnosticLogging) {
            // The settings process hears from the app which file it writes, and asks it to look again.
            remote?.perform(ToolsLink.refresh)
            try? await Task.sleep(for: .milliseconds(50))
            currentLogFileName = (
                DiagnosticLogger.shared.currentLogFile
                    ?? DiagnosticLogger.shared.latestLogFile
            )?.lastPathComponent
        }
        .confirmationDialog(
            pendingAction?.confirmationTitle ?? "",
            item: $pendingAction,
            titleVisibility: .visible
        ) { action in
            Button(action.confirmationButtonTitle, role: .destructive) {
                Task { await perform(action) }
            }
            Button("Cancel", role: .cancel) { /* The dialog dismisses itself; cancelling needs no other work. */ }
        } message: { action in
            Text(action.confirmationMessage)
        }
        .confirmationDialog("Open visibility recovery?", isPresented: $confirmsVisibilityRecovery, titleVisibility: .visible) {
            Button("Quit \(Constants.displayName) and Open Recovery") {
                Task {
                    isBusy = true
                    defer { isBusy = false }
                    do {
                        try await ToolsTasks.perform(.openRecovery, appState: appState, remote: remote)
                    } catch {
                        failedAction = nil
                        errorMessage = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) { /* The dialog dismisses itself; cancelling needs no other work. */ }
        } message: {
            Text("\(Constants.displayName) will quit normal mode so neither hiding mechanism can interfere. Your saved layout is kept. Native hiding will remain off after recovery.")
        }
        .errorAlert(failedAction?.errorTitle ?? "Couldn’t run tool", message: $errorMessage, role: .cancel)
    }

    // MARK: Tabs

    @ViewBuilder
    private var diagnosticsTab: some View {
        ThawSection("Diagnostics") {
            diagnosticLoggingToggle
            if settings.enableDiagnosticLogging {
                DiagnosticLogRotationRows(settings: settings)
                if let logFileName {
                    LabeledContent("Current file") {
                        Text(logFileName)
                            .foregroundStyle(ThawInk.supporting)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        DiagnosticFilesSection.current(appState, remote: remote)
        // The move record is the log's live view, so it shows only while
        // the log is being written.
        if settings.enableDiagnosticLogging {
            MoveInspectorSection()
        }
    }

    /// Whether the app can read macOS's order table: asked of the app over the link from the settings process,
    /// which never touches the menu bar mechanism.
    private var isLayoutTableReadable: Bool {
        SearchModel.isLayoutTableReadable(appState, remote: remote)
    }

    /// The file the app is logging to. Its settings process shows the name the app sent.
    private var logFileName: String? {
        remote == nil ? currentLogFileName : settings.appReport.status.logFileName
    }

    /// These delete preferences or quit apps. The positions reset writes the
    /// backups listed below them, and its text points down to them.
    @ViewBuilder
    private var repairTab: some View {
        ThawSection("Repair") {
            toolRow(
                title: "Missing menu bar items",
                detail: "Restore app visibility without resetting your layout. Normal hiding stops while a separate recovery window is open.",
                buttonTitle: "Restore Missing Items…"
            ) {
                confirmsVisibilityRecovery = true
            }

            toolRow(
                title: "Menu bar",
                detail: "Restart the menu bar when it gets stuck, for example when it stays on top of full-screen apps. Your layout is kept, and \(Constants.displayName) relaunches afterward.",
                buttonTitle: "Restart Menu Bar…",
                statusFor: .restartMenuBar
            ) {
                pendingAction = .restartMenuBar
            }
            .settingsSearchAnchor("tools.restartMenuBar")

            Toggle("Restart the menu bar when it stops responding", isOn: $restartsUnresponsiveMenuBar)
                .annotation(
                    "When the menu bar hasn’t responded for 15 seconds, \(Constants.displayName) restarts it.",
                    more: "As Restart Menu Bar does: your layout is kept. It happens once each time the menu bar gets stuck."
                )

            // Shown only while the app can read the order table; without it a rebuild would only refuse.
            if MaintenanceTools.layoutWritesAreAvailable, isLayoutTableReadable {
                toolRow(
                    title: "Saved layout",
                    detail: "Writes your saved layout to the menu bar again, through the same checks a Layout edit takes: items on the bar and items stuck off it go back where your layout says. Items in macOS's overflow and Apple's own items stay where they are. What the bar shows is backed up first, and Layout backups below can put it back. To move every item into one section instead, use Reset Layout on the Layout page.",
                    buttonTitle: "Rebuild Saved Layout…",
                    statusFor: .resetMenuBarLayoutPositions
                ) {
                    pendingAction = .resetMenuBarLayoutPositions
                }
                .settingsSearchAnchor("tools.resetMenuBarLayoutPositions")
            }

            toolRow(
                title: "Permissions",
                detail: "Clear Accessibility, Screen Recording and the files you picked for \(Constants.displayName), then quit so you can grant them again on next launch.",
                buttonTitle: "Reset Permissions…",
                role: .destructive,
                statusFor: .resetPermissions
            ) {
                pendingAction = .resetPermissions
            }
            .settingsSearchAnchor("tools.resetPermissions")
            // Reduced mode is off the visible UI until it moves to its own app; the task stays for the link.
        }
        if MaintenanceTools.layoutWritesAreAvailable, isLayoutTableReadable {
            LayoutBackupsSection(refreshToken: backupsRefresh, remote: remote)
        }
        SettingsBackupsSection(settings: appState.settings, remote: remote)
        MacOSChecklistSection()
    }

    private var resetTab: some View {
        ThawSection("Reset") {
            toolRow(
                title: "All settings",
                detail: "Restore every setting to its default and clear the apps allowed to change them, the welcome and What's New, dismissed tips and item pictures. Item and notch shortcuts are cleared. New menu bar spacing takes effect when apps relaunch. Your menu bar layout and saved profiles stay. Repair can restore backed-up preferences. Permissions and cleared shortcuts stay cleared.",
                buttonTitle: "Reset \(Constants.displayName)…",
                role: .destructive,
                statusFor: .resetSettings
            ) {
                pendingAction = .resetSettings
            }
            .settingsSearchAnchor("tools.resetAllSettings")
        }
    }

    private var diagnosticLoggingToggle: some View {
        Toggle("Detailed logging", isOn: $settings.enableDiagnosticLogging)
            .annotation {
                Text(
                    """
                    Saves logs in ~/Library/Logs/Rebrab/ and sample menu bar pictures in your temporary folder. \
                    These can include app names and private text. Turn logging off when you finish troubleshooting. \
                    Short crash reports are saved even when this is off.
                    """
                )
            }
            .settingsSearchAnchor("advanced.enableDiagnosticLogging")
    }

    private func toolRow(
        title: LocalizedStringResource,
        detail: LocalizedStringResource,
        buttonTitle: LocalizedStringResource,
        role: ButtonRole? = nil,
        statusFor tool: MaintenanceToolAction? = nil,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.compact) {
            HStack(alignment: .top, spacing: ThawSpacing.gutter) {
                Text(title)
                    .annotation(detail, spacing: ThawSpacing.tight, font: ThawType.footnote, foregroundStyle: ThawInk.supporting)
                Button(buttonTitle, role: role, action: action)
                    .buttonStyle(.settingsGlass)
            }
            if let tool, statusAction == tool, let statusMessage {
                Text(statusMessage)
                    .font(ThawType.detail)
                    .foregroundStyle(ThawInk.supporting)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @MainActor
    private func perform(_ action: MaintenanceToolAction) async {
        pendingAction = nil
        isBusy = true
        statusMessage = nil
        statusAction = action
        defer { isBusy = false }

        do {
            try await ToolsTasks.perform(.run(action), appState: appState, remote: remote, report: { event in
                guard case let .message(message) = event else { return }
                reportSuccess(message)
            })
        } catch {
            failedAction = action
            errorMessage = error.localizedDescription
        }
        backupsRefresh += 1
    }

    private func reportSuccess(_ message: String) {
        statusMessage = message
        AccessibilityAnnouncements.post(message)
    }
}

/// A repair or reset on the page. The raw value names it to the app when the settings process asks for it.
nonisolated enum MaintenanceToolAction: String, Codable, Identifiable, Sendable {
    case resetSettings
    case resetMenuBarLayoutPositions
    case restartMenuBar
    case resetPermissions
    case enterReducedMode

    var id: Self {
        self
    }
}

/// The words that ask before a tool runs, and that name it when it fails.
@MainActor
extension MaintenanceToolAction {
    var confirmationTitle: String {
        switch self {
        case .resetSettings: String(localized: "Reset all settings?")
        case .resetMenuBarLayoutPositions: String(localized: "Rebuild your saved layout?")
        case .restartMenuBar: String(localized: "Restart the menu bar?")
        case .resetPermissions: String(localized: "Reset permissions?")
        case .enterReducedMode: String(localized: "Switch to Reduced mode?")
        }
    }

    var errorTitle: LocalizedStringResource {
        switch self {
        case .resetSettings: "Couldn’t reset settings"
        case .resetMenuBarLayoutPositions: "Couldn’t rebuild your saved layout"
        case .restartMenuBar: "Couldn’t restart the menu bar"
        case .resetPermissions: "Couldn’t reset permissions"
        case .enterReducedMode: "Couldn’t switch to Reduced mode"
        }
    }

    var confirmationButtonTitle: LocalizedStringResource {
        switch self {
        case .resetSettings: "Reset"
        case .resetMenuBarLayoutPositions: "Rebuild Saved Layout"
        case .restartMenuBar: "Restart Menu Bar"
        case .resetPermissions: "Reset Permissions"
        case .enterReducedMode: "Switch"
        }
    }

    var confirmationMessage: LocalizedStringResource {
        switch self {
        case .resetSettings:
            "Every setting goes back to its default, and Rebrab forgets the apps allowed to change settings, the welcome and What's New, dismissed tips and item pictures. Item and notch shortcuts are cleared. New menu bar spacing takes effect when apps relaunch. Your menu bar layout and saved profiles stay. Repair can restore backed-up preferences. Permissions and cleared shortcuts stay cleared."
        case .resetMenuBarLayoutPositions:
            "Items on the bar and items stuck off it go back to the section and place your layout gives them; items in macOS's overflow and Apple's own items stay where they are. What the bar shows is backed up first, and Layout backups on this page can put it back."
        case .restartMenuBar:
            "The menu bar will disappear for a moment and come back. Your layout is kept. \(Constants.displayName) relaunches afterward."
        case .resetPermissions:
            "Accessibility and Screen Recording are cleared for \(Constants.displayName), along with access to the menu bar layout table, Control Center’s app list and any sync folder you chose. \(Constants.displayName) quits so you can grant them again on next launch."
        case .enterReducedMode:
            "\(ReducedModeOfferButton.consequence) \(Constants.displayName) relaunches as one icon; switch back from its menu."
        }
    }
}

nonisolated enum TroubleshootingTab: CaseIterable, ThawTab {
    case diagnostics
    case repair
    case reset

    /// The tab holding a search result's section.
    init?(section: String) {
        switch section {
        case "Diagnostics", "Files for a bug report": self = .diagnostics
        case "Repair": self = .repair
        case "Reset": self = .reset
        default: return nil
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .diagnostics: "Diagnostics"
        case .repair: "Repair"
        case .reset: "Reset"
        }
    }

    var systemImage: String {
        switch self {
        case .diagnostics: "stethoscope"
        case .repair: "wrench.and.screwdriver"
        case .reset: "arrow.counterclockwise"
        }
    }
}
