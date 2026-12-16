//
//  ClipboardSettingsView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

struct InactiveClipboardSettings: View {
    @State private var confirming = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recording is stopped. Turning this module off keeps encrypted history and pins. Turning it back on resumes any previously authorized recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Clear History…", role: .destructive) { confirming = true }
                .alert("Clear all clipboard history and pins?", isPresented: $confirming) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear History", role: .destructive) { clear() }
                } message: {
                    Text("This removes saved copies and pins from this Mac. Recording stays stopped while the module is off.")
                }
            if let message { Text(verbatim: message).font(.caption) }
        }
    }

    private func clear() {
        do {
            let gate = ClipboardGate(open: ClipboardSession.unlocked)
            try ClipboardStore.local().clear(permit: gate.issue())
            message = String(localized: "History and pins cleared.")
        } catch {
            message = String(localized: "Deletion did not finish. Unlock this Mac and try Clear History again.")
        }
    }
}

struct ClipboardSettingsView: View {
    let history: ClipboardHistory
    @State private var confirmEnable = false
    @State private var confirmClear = false
    @State private var revoke = false
    @State private var app = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if history.unlocked {
                controls
                if history.canConfigure {
                    if history.settings.privacy {
                        access
                        retention
                    }
                    exclusions
                }
                if history.available {
                    ClipboardBrowserView(history: history, tray: false)
                        .frame(height: 186)
                }
                if history.restoreWarning {
                    Text("Couldn’t restore your clipboard. Check its contents before pasting again.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let error = history.error {
                    Text(verbatim: error).font(.caption).foregroundStyle(.red)
                }
            } else {
                Text("Unlock this Mac to manage clipboard history.")
            }
        }
        .onChange(of: history.unlocked) { _, unlocked in
            if !unlocked {
                app = ""
                confirmEnable = false
                confirmClear = false
            }
        }
        .onDisappear { app = "" }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !history.settingsLoaded {
                    Button("Retry Loading Privacy Settings") { history.setUnlocked(true) }
                } else if history.pending == .stop || history.pending == .policy {
                    Button("Retry Stop") { history.disable() }
                } else if history.available {
                    Button("Stop Recording") { history.disable() }
                } else {
                    Button("Enable Recording…") { confirmEnable = true }
                        .disabled(history.needsClear)
                }
                Button("Clear History…", role: .destructive) {
                    revoke = history.pending == .revoke
                    confirmClear = true
                }
                if history.settings.privacy, history.pending == nil, !history.needsClear {
                    Button("Revoke Access…", role: .destructive) {
                        revoke = true
                        confirmClear = true
                    }
                }
            }
            Text("Stopping preserves encrypted history. Clear removes all items, including pins. Revoking access also stops recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .alert("Record what you copy?", isPresented: $confirmEnable) {
            Button("Cancel", role: .cancel) {}
            Button("Allow and Record") { history.enable() }
        } message: {
            Text("Rebrab saves text you copy, encrypted on this Mac. Filters can miss passwords, tokens and other secrets. The frontmost app is only a clue to who copied an item. App exclusions may miss copies, especially when the app is unknown. Of two copies in two seconds, only the last may be saved. Pinned copies stay until removed. Rich text, images with on-device text recognition, and file links each have a separate switch.")
        }
        .alert(revoke ? "Revoke access and clear history?" : "Clear all clipboard history and pins?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { history.clear(revoke: revoke) }
        } message: {
            if revoke {
                Text("Recording stops and Rebrab deletes all saved clipboard items and pins from this Mac.")
            } else {
                Text("This deletes saved clipboard items and pins. If recording is enabled, future copies can still be saved.")
            }
        }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 6) {
            if history.available, !history.allowed {
                Button("Request Access") { history.requestAccess() }
                    .disabled(history.requesting)
                Text("Allow Paste from Other Apps in System Settings. Request Access may read the current text once and discards it. Recording starts with your next copy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Toggle("Include rich text formatting", isOn: binding(\.richText))
            Toggle("Include images and recognize text on this Mac", isOn: binding(\.images))
            Toggle("Include file links without copying file contents", isOn: binding(\.files))
            Toggle("Delete an item after a successful drag", isOn: binding(\.deleteAfterDrag))
            Text("These formats may also contain secrets. Turning a format off affects future copies. Clear History to remove earlier ones.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var retention: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Keep unpinned copies for", selection: binding(\.retentionHours)) {
                Text("An hour").tag(1)
                Text("A day").tag(24)
                Text("A week").tag(168)
                Text("30 days").tag(720)
            }
            Stepper("Up to \(history.settings.itemLimit) unpinned copies", value: binding(\.itemLimit), in: 1 ... 100)
            Text("Older copies expire when Rebrab next checks history. Pins stay until removed, up to 50 pins or 128 MB. History uses up to 256 MB in all.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var exclusions: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Excluded apps").font(.headline)
            Text("Best effort. Rebrab checks the frontmost app at copy time. The writer may be different or unknown. Adding an app won’t remove older copies.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Bundle identifier", text: $app)
                    .autocorrectionDisabled()
                Button("Exclude") {
                    history.configure(\.ignoredApps, to: history.settings.ignoredApps + [app])
                    app = ""
                }
                .disabled(!ClipboardSettings.validIdentifier(app) || history.settings.ignoredApps.count >= 100 || history.settings.ignoredApps.contains(app))
            }
            ForEach(history.settings.ignoredApps, id: \.self) { identifier in
                HStack {
                    Text(verbatim: identifier).lineLimit(1)
                    Spacer()
                    Button("Remove") {
                        history.configure(\.ignoredApps, to: history.settings.ignoredApps.filter { $0 != identifier })
                    }
                }
            }
        }
    }

    private func binding<T>(_ key: WritableKeyPath<ClipboardSettings, T>) -> Binding<T> {
        Binding(get: { history.settings[keyPath: key] }, set: { history.configure(key, to: $0) })
    }
}
