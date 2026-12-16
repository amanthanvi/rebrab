//
//  HookPreview.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

struct HookPreview: View {
    let change: HookChange
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        if change.action == .cleanup {
            cleanup
        } else {
            preview
        }
    }

    private var cleanup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No Rebrab hooks found").font(.title2)
            Text(verbatim: change.target.path).textSelection(.enabled)
            Text("This configuration will stay unchanged. If you installed hooks in another folder, cancel and choose that folder.")
            if change.saved != nil {
                Text("A private backup remains after an interrupted change. It may contain older settings or secrets. Delete it only if you no longer need it.")
                Text(verbatim: change.backup.path).textSelection(.enabled).font(.caption)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                if change.saved != nil {
                    Button("Delete leftover backup", role: .destructive, action: confirm)
                } else {
                    Button("Forget installation", action: confirm)
                }
            }
        }
        .padding(22)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            if change.removing {
                Text("Remove \(change.spec.agent.name) hooks?").font(.title2)
            } else {
                Text("Install \(change.spec.agent.name) hooks?").font(.title2)
            }
            if change.after == nil {
                Text("Rebrab will remove the file it created.")
            } else if change.before == nil {
                Text("Rebrab will create this file.")
            } else {
                Text("Rebrab will change only its own hook groups in this file.")
            }
            Text(verbatim: change.target.path).textSelection(.enabled)
            if !change.removing {
                Text("The private backup can contain secrets from your settings. Removing the hooks deletes the backup.")
                Text(verbatim: change.backup.path).textSelection(.enabled).font(.caption)
                if change.spec.agent == .codex {
                    Text("Codex runs these hooks through your login shell. Your profile can print output or slow each event. Review the new hooks in /hooks before they can report. Automatic review may resolve a request before the alert clears.")
                } else {
                    Text("Use Claude Code 2.1.139 or later in a trusted folder. A request for input can stay visible for two minutes after you answer.")
                }
                Text("Only status and hashed identifiers stay on this Mac. Remove hooks before moving or deleting Rebrab.")
            }
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: change.groups)
                    .textSelection(.enabled)
                    .font(.system(.caption, design: .monospaced))
                    .padding(10)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                if change.removing {
                    Button("Remove hooks", role: .destructive, action: confirm)
                } else {
                    Button("Install hooks", action: confirm)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: false)
        .padding(22)
        .frame(width: 550, height: 580)
    }
}

extension HookProblem {
    var message: String {
        switch self {
        case .invalidJSON: String(localized: "Check the JSON syntax, duplicate keys and hook arrays before trying again.")
        case .tooLarge: String(localized: "Rebrab can check configuration files up to 1 MB.")
        case .alreadyInstalled: String(localized: "Hooks are already installed. Review them again to remove them.")
        case .modified: String(localized: "Some hook entries have changed. Review the Rebrab entries manually before trying again.")
        case .disabled: String(localized: "Claude Code settings disable user hooks. Rebrab won’t change that setting.")
        case .unsupportedCodex: String(localized: "Rebrab can’t safely combine hooks.json with these TOML settings. Check for hook tables or feature overrides.")
        case .unsafePath: String(localized: "Install Rebrab in Applications on a writable local disk. Codex also requires an app path without spaces or shell characters.")
        case .unsafeTarget: String(localized: "Choose an existing folder you own. Rebrab skips linked, shared or locked configuration files.")
        case .changed: String(localized: "The file changed. Review the current file before trying again.")
        case .backup: String(localized: "Check the private backup in Application Support › Rebrab › AgentHooks before trying again.")
        case .write: String(localized: "Rebrab couldn’t complete the change. Check file permissions and review the hooks again.")
        case let .recovery(path): String(localized: "The file changed during the update. Compare the saved copy at \(path).")
        }
    }
}
