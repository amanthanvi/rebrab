//
//  SettingsProcessHost+Handoff.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension HandoffDirectory.Failure {
    /// The case and its errno, such as `parent(1)`: a fixed name and a number, safe for public logs.
    var logToken: String {
        String(describing: self)
    }
}

extension SettingsProcessHost {
    /// The handoff directory of the generation now linked, for `ProfilesAppLink`'s handler, which reads it right after
    /// `answer` checked that the request came from that generation (`isCurrentRequestEndpoint`). Nil when it has none.
    var currentImportHandoff: HandoffDirectory? {
        handoffs.directory(generation: generation)
    }
}

/// The import handoff's directories on the host, one for each link generation (#428 PR 3b, design r3 §6, r4 §6, r7 §8). A
/// generation's directory is made before its child is launched, named to the child with `--link-token`, and released
/// wherever that generation is let go. Release is idempotent, so every such place can call it.
@MainActor
final class SettingsLinkHandoffs {
    /// The argument that names the generation's directory to the child. It goes after the pane, before the testing arguments.
    nonisolated static let argument = "--link-token"

    /// Where the directories go. With none, nothing is made, and every child is launched without a token (tests, by default).
    let root: URL?
    private let makeToken: () -> UUID
    private var directories: [Int: HandoffDirectory] = [:]

    init(root: URL?, makeToken: @escaping () -> UUID = UUID.init) {
        self.root = root
        self.makeToken = makeToken
    }

    /// The per-user temporary folder (`confstr`, which ignores `TMPDIR`), the root both ends use; nil if it can't be read.
    nonisolated static var defaultRoot: URL? {
        ModuleEventSocketPath.darwinUserTempDirectory()
    }

    /// Removes the directories that hosts no longer running left behind, at launch (`HandoffDirectory.sweep`).
    nonisolated static func sweepAtLaunch() {
        if let root = defaultRoot { HandoffDirectory.sweep(root: root) }
    }

    /// Makes a generation's directory and returns the arguments that name it: `--link-token` and the token that won, after an
    /// `EEXIST` retry too. Without a root, or if the directory can't be made, it returns none: the other panes work, and an
    /// import is refused with a message.
    func create(generation: Int) -> [String] {
        guard let root else { return [] }
        do {
            let directory = try HandoffDirectory.create(root: root, makeToken: makeToken)
            directories[generation] = directory
            return [Self.argument, directory.token.uuidString]
        } catch {
            HandoffDirectory.diagLog.error("Couldn't make the import handoff directory, so Settings opens without one: \(error.logToken)")
            return []
        }
    }

    /// The directory of a generation, until it's released.
    func directory(generation: Int) -> HandoffDirectory? {
        directories[generation]
    }

    /// Lets a generation's directory go: removes it and what it holds (`HandoffDirectory.release`). A later call does nothing.
    func release(generation: Int) {
        directories.removeValue(forKey: generation)?.release()
    }

    /// The child's side, once at startup: opens the directory the host named, creating nothing. The leaf name is built from
    /// the parsed UUID, never from the argument's text, so case can't split the two ends. Nil without a token, with one that
    /// isn't a UUID, or when the directory can't be opened and verified; an import then fails with a message.
    nonisolated static func childDirectory(arguments: [String], hostPID: pid_t, root: URL? = defaultRoot) -> HandoffDirectory? {
        guard let index = arguments.firstIndex(of: argument) else { return nil }
        guard arguments.indices.contains(index + 1), let token = UUID(uuidString: arguments[index + 1]), let root,
              let directory = try? HandoffDirectory.open(root: root, hostPID: hostPID, token: token)
        else {
            HandoffDirectory.diagLog.error("Couldn't open the import handoff directory the app named")
            return nil
        }
        return directory
    }
}
