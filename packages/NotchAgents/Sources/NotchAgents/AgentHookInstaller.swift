//
//  AgentHookInstaller.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation
import NotchCoreUI

/// Preview carries the exact bytes and identity to compare before committing.
/// It is held only while the confirmation sheet is open. UI shows the groups
/// separately, never a file or a diff that might disclose the user's secrets.
struct HookChange: Identifiable, Sendable {
    enum Action {
        case install, remove, cleanup
    }

    let id = UUID()
    let action: Action
    let bookmark: Data?
    let spec: HookSpec
    let directoryID: HookDirectory.Identity
    let target: URL
    let backup: URL
    let groups: String
    var removing: Bool { action != .install }
    let before: HookFile?
    let after: Data?
    let saved: HookFile?
    let codexConfig: HookFile?

    /// Remember the location before the first write, including a folder selected
    /// by the launching shell. Recovery must reach this directory after a restart.
    @MainActor func rememberFolder(in defaults: NotchDefaults) {
        if let bookmark { defaults.set(bookmark, forKey: spec.agent.bookmarkKey) }
    }

    @MainActor func recordSuccess(in defaults: NotchDefaults) {
        rememberFolder(in: defaults)
        defaults.set(action == .install, forKey: spec.agent.installedKey)
        defaults.removeObject(forKey: spec.agent.lastSignalKey)
    }
}

struct AgentHookInstaller: Sendable {
    let spec: HookSpec
    let folder: URL
    let support: URL

    var filename: String {
        spec.agent == .claude ? "settings.json" : "hooks.json"
    }

    // A bookmarked folder may move between install and removal.
    private func backupName(in directory: HookDirectory) -> String {
        "\(spec.agent.rawValue)-\(directory.identity.device)-\(directory.identity.inode).original"
    }

    func preview(expectingRemoval: Bool = false) throws -> HookChange {
        let directory = try HookDirectory(folder)
        let before = try directory.snapshot(filename)
        let installed = try before.flatMap { try HookEditor.owned(in: $0.bytes, agent: spec.agent, owner: spec.owner) }
        let backups = try HookDirectory.backups(support, owner: spec.owner.rawValue, create: false)
        let name = backupName(in: directory)
        let staged = try backups?.snapshot(name + ".pending")
        let completed = try backups?.snapshot(name)
        guard staged == nil || completed == nil else { throw HookProblem.backup }
        let saved = completed ?? staged
        let actualName = staged == nil ? name : name + ".pending"
        let action: HookChange.Action
        let after: Data?
        var codexConfig: HookFile?
        var bookmark: Data?
        if let installed, let before {
            guard staged == nil else { throw HookProblem.backup }
            // Missing backup: retain all empty containers rather than guessing who created them.
            let original = saved?.bytes ?? before.bytes
            action = .remove
            after = try HookEditor.remove(installed, from: before.bytes, original: original.isEmpty ? nil : original)
        } else if saved != nil || expectingRemoval {
            // A stale preference or an interrupted write never turns a Remove click into Install.
            action = .cleanup
            after = before?.bytes
        } else {
            action = .install
            try checkHelper()
            codexConfig = try checkCodexConfig(in: directory)
            bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            after = try HookEditor.add(spec, to: before?.bytes)
        }
        if action != .cleanup, let before, before.mode & 0o200 == 0 { throw HookProblem.unsafeTarget }
        let actual = installed ?? spec
        return try HookChange(
            action: action,
            bookmark: bookmark,
            spec: actual,
            directoryID: directory.identity,
            target: folder.appending(path: filename),
            backup: support.appending(path: "AgentHooks/\(spec.owner.rawValue)/Backups/\(actualName)"),
            groups: action == .cleanup ? "" : actual.preview(),
            before: before,
            after: after,
            saved: saved,
            codexConfig: codexConfig
        )
    }

    func commit(_ change: HookChange) throws {
        let directory = try HookDirectory(folder)
        let name = backupName(in: directory)
        let selected = change.backup.lastPathComponent
        guard directory.identity == change.directoryID, change.target == folder.appending(path: filename),
              change.spec.owner == spec.owner, change.spec.agent == spec.agent,
              selected == name || selected == name + ".pending",
              try directory.snapshot(filename) == change.before else { throw HookProblem.changed }
        if change.action == .install {
            try prepareInstall(change, in: directory)
        }
        let backups = try HookDirectory.backups(support, owner: spec.owner.rawValue, create: change.action == .install)
        let other = selected == name ? name + ".pending" : name
        guard try backups?.snapshot(selected) == change.saved, try backups?.snapshot(other) == nil else { throw HookProblem.changed }
        switch change.action {
        case .install:
            guard let backups else { throw HookProblem.backup }
            try install(change, in: directory, backups: backups, name: name)
        case .remove, .cleanup:
            if change.action == .remove {
                try directory.replace(filename, expected: change.before, with: change.after)
            }
            guard try directory.snapshot(filename)?.bytes == change.after else { throw HookProblem.changed }
            if let saved = change.saved {
                try backups?.discardBackup(selected, expected: saved)
            }
        }
    }

    private func prepareInstall(_ change: HookChange, in directory: HookDirectory) throws {
        try checkHelper()
        guard change.spec == spec, try checkCodexConfig(in: directory) == change.codexConfig else { throw HookProblem.changed }
        if mkdir(support.path, 0o700) != 0, errno != EEXIST { throw HookProblem.backup }
        _ = try HookDirectory(support)
    }

    private func install(_ change: HookChange, in directory: HookDirectory, backups: HookDirectory, name: String) throws {
        let original = change.before?.bytes ?? Data()
        try backups.replace(name, expected: nil, with: original, stagingName: name + ".pending")
        guard let saved = try backups.snapshot(name), saved.bytes == original, saved.mode & 0o777 == 0o600 else {
            throw HookProblem.backup
        }
        do {
            try directory.replace(filename, expected: change.before, with: change.after)
        } catch {
            // Keep conflicting versions for explicit recovery. When nothing changed,
            // the duplicate of the original no longer has a purpose.
            if try directory.snapshot(filename) == change.before {
                try backups.discardBackup(name, expected: saved)
            }
            throw error
        }
    }

    private func checkHelper() throws {
        try spec.validatePath()
        let url = URL(filePath: spec.helper)
        var info = stat()
        guard !spec.helper.contains("/AppTranslocation/"), lstat(spec.helper, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, access(spec.helper, X_OK) == 0,
              let volume = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeIsRemovableKey]),
              volume.volumeIsReadOnly == false, volume.volumeIsRemovable == false else { throw HookProblem.unsafePath }
    }

    /// Rebrab never enables existing hooks, rewrites TOML, touches notify or grants trust.
    /// Refuse ambiguous inline hooks and explicit overrides rather than merging two layers.
    private func checkCodexConfig(in directory: HookDirectory) throws -> HookFile? {
        guard spec.agent == .codex, let config = try directory.snapshot("config.toml") else { return nil }
        guard let text = String(data: config.bytes, encoding: .utf8),
              !text.contains(#"\u"#), !text.contains(#"\U"#) else { throw HookProblem.unsupportedCodex }
        var features = false
        var state = false
        for line in text.split(whereSeparator: \.isNewline) {
            let compact = line.prefix { $0 != "#" }.filter { !$0.isWhitespace }
            if compact.isEmpty { continue }
            if compact.hasPrefix("[") {
                features = compact == "[features]"
                state = Self.isHookStateHeader(line)
                if state { continue }
            } else if state {
                guard Self.isHookStateValue(line) else { throw HookProblem.unsupportedCodex }
                continue
            }
            if compact == "features.hooks=true" || (features && compact == "hooks=true") { continue }
            let key = line.prefix { $0 != "#" && $0 != "=" }
            if key.contains("hooks") || (line.contains("{") && line.contains("hooks")) {
                throw HookProblem.unsupportedCodex
            }
        }
        return config
    }

    // Codex records a decision per handler in [hooks.state."…"]. These are not
    // inline event registrations. Admit only the generated shape, never edit it,
    // and keep declining unknown fields, explicit disables and event tables.
    private static func isHookStateHeader(_ line: Substring) -> Bool {
        line.wholeMatch(of: #/[ \t]*\[[ \t]*hooks[ \t]*\.[ \t]*state[ \t]*\.[ \t]*(?:"[^"\\]+"|'[^']+')[ \t]*\][ \t]*(?:#.*)?/#) != nil
    }

    private static func isHookStateValue(_ line: Substring) -> Bool {
        line.wholeMatch(of: #/[ \t]*trusted_(?:content_)?hash[ \t]*=[ \t]*(?:"[^"\\]+"|'[^']+')[ \t]*(?:#.*)?/#) != nil
            || line.wholeMatch(of: #/[ \t]*enabled[ \t]*=[ \t]*true[ \t]*(?:#.*)?/#) != nil
    }
}
