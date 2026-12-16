//
//  NotchPermissionsSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCore
import SwiftUI
import ThawUI

/// The permissions notch modules may ask for, each with where it stands and which modules ask.
/// It only reads status and opens System Settings: Privacy can run in the settings process, where
/// nothing may prompt and the notch isn't running.
struct NotchPermissionsSection: View {
    /// One row: a permission kind, how the row names it, and who asks for it.
    struct Row: Identifiable {
        let kind: NotchPermissionKind
        let title: String
        let askedBy: String

        var id: NotchPermissionKind {
            kind
        }
    }

    /// The menu bar under the notch reuses the app's Screen Recording permission, so this row
    /// follows the same grant as the Permissions row above.
    let screenRecording: ScreenRecordingPermission

    @State private var statuses = [NotchPermissionKind: NotchPermissionStatus]()

    static let rows = [
        Row(
            kind: .accessibility,
            title: NotchPermissionKind.accessibility.title,
            askedBy: String(localized: "Clipboard History uses the same grant as menu bar control. Copy works without it.")
        ),
        Row(
            kind: .automation,
            title: NotchPermissionKind.automation.title,
            askedBy: String(localized: "Now Playing asks once for each app it controls: Music, Spotify and other apps.")
        ),
        Row(
            kind: .inputMonitoring,
            title: NotchPermissionKind.inputMonitoring.title,
            askedBy: String(localized: "Read by HUDs and AirPods, which asks for nothing itself.")
        ),
        Row(
            kind: .bluetooth,
            title: NotchPermissionKind.bluetooth.title,
            askedBy: String(localized: "Asked for by HUDs and AirPods, only when you switch on AirPods and Beats or Other Bluetooth devices.")
        ),
        Row(
            kind: .location,
            title: NotchPermissionKind.location.title,
            askedBy: String(localized: "Asked for by Weather, only for Use my location.")
        ),
        Row(
            kind: .calendars,
            title: NotchPermissionKind.calendars.title,
            askedBy: String(localized: "Asked for by Calendar.")
        ),
        Row(
            kind: .pasteboard,
            title: NotchPermissionKind.pasteboard.title,
            askedBy: String(localized: "Asked for by Clipboard History. macOS shows no prompt for it: only System Settings can allow it.")
        ),
        Row(
            kind: .screenRecording,
            title: String(localized: "Menu bar under the notch"),
            askedBy: String(localized: "Never asked for by the notch. Its page shows pictures only if Screen Recording was already allowed.")
        ),
    ].filter { NotchModuleRegistry.current.permissions.contains($0.kind) }

    var body: some View {
        ThawSection("Notch suite") {
            Text("These are the permissions the notch can use. Turning on the notch alone requests none of them.")
                .foregroundStyle(ThawInk.supporting)

            ForEach(Self.rows) { row in
                rowView(row)
            }
        }
        .settingsSearchAnchor("privacy.notchPermissions")
        .onAppear(perform: refresh)
        // A grant made in System Settings shows when the person comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func rowView(_ row: Row) -> some View {
        HStack(alignment: .firstTextBaseline) {
            label(row)
            Spacer()
            statusView(for: row.kind)
            if let url = row.kind.settingsURL {
                Button("Open System Settings") {
                    open(url, for: row.kind)
                }
                .buttonStyle(.settingsGlass)
            }
        }
        .annotation {
            Text(verbatim: "\(row.kind.purpose) \(row.askedBy)")
        }
    }

    /// The same icon box and spacing as the Permissions rows.
    private func label(_ row: Row) -> some View {
        HStack(spacing: ThawSpacing.base) {
            Image(systemName: Self.iconName(for: row.kind))
                .font(ListStyle.symbolFont)
                .foregroundStyle(Self.iconColor(for: row.kind))
                .frame(width: ListStyle.iconBox, height: ListStyle.iconBox)
                .accessibilityHidden(true)
            Text(verbatim: row.title)
        }
    }

    @ViewBuilder
    private func statusView(for kind: NotchPermissionKind) -> some View {
        let status = status(for: kind)
        if status == .granted {
            Label {
                Text("Granted")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .foregroundStyle(.green)
            .labelStyle(.titleAndIcon)
        } else {
            Text(Self.statusText(status, kind: kind))
                .foregroundStyle(ThawInk.supporting)
        }
    }

    // MARK: Status

    private func status(for kind: NotchPermissionKind) -> NotchPermissionStatus? {
        kind == .screenRecording
            ? NotchPermissionAccess.status(granted: screenRecording.hasPermission)
            : statuses[kind]
    }

    /// Reads every status without prompting. Automation has no answer without an app, so it has none.
    private func refresh() {
        var read = [NotchPermissionKind: NotchPermissionStatus]()
        for row in Self.rows where row.kind != .screenRecording {
            if let permission = row.kind.permission {
                read[row.kind] = NotchPermissionAccess.status(permission)
            }
        }
        statuses = read
    }

    private func open(_ url: URL, for kind: NotchPermissionKind) {
        if kind == .screenRecording {
            // Through the permission, so its rows notice a grant on return.
            screenRecording.openSettingsPane()
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// The words for a status that isn't granted. Screen Recording can't tell a refusal from never
    /// asked, and Automation is asked once for each app.
    static func statusText(_ status: NotchPermissionStatus?, kind: NotchPermissionKind) -> LocalizedStringResource {
        switch (kind, status) {
        case (.automation, _): "Asked per app"
        case (_, .granted): "Granted"
        case (.screenRecording, _): "Not granted"
        case (_, .denied): "Not allowed"
        case (_, .notAsked): "Not asked yet"
        case (_, .unknown), (_, nil): "Unknown"
        }
    }

    // MARK: Icons

    private static func iconName(for kind: NotchPermissionKind) -> String {
        switch kind {
        case .accessibility: "accessibility"
        case .screenRecording: "record.circle"
        case .automation: "gearshape.2"
        case .location: "location.fill"
        case .calendars: "calendar"
        case .bluetooth: "airpods"
        case .inputMonitoring: "keyboard"
        case .pasteboard: "doc.on.clipboard"
        }
    }

    private static func iconColor(for kind: NotchPermissionKind) -> Color {
        switch kind {
        case .accessibility, .location, .bluetooth: .blue
        case .screenRecording, .calendars: .red
        case .automation, .inputMonitoring: .gray
        case .pasteboard: .orange
        }
    }
}
