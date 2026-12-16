//
//  AgentsHost.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation

/// Only the app holding the single-instance lock can listen or offer to edit hooks.
/// Unsigned test builds are never hook owners, even when launched directly.
public struct AgentsHost: Sendable {
    let owner: HookOwner?
    let socket: AgentSocket?
    let helper: URL
    let support: URL

    public init(mayListen: Bool) {
        let bundle = Bundle.main
        let owner = mayListen && bundle.bundleURL.pathExtension == "app" ? bundle.bundleIdentifier.flatMap(HookOwner.init(rawValue:)) : nil
        self.owner = owner
        socket = owner.flatMap(AgentSocket.init(owner:))
        helper = bundle.bundleURL.appending(path: "Contents/Helpers/rebrab-agent-hook")
        support = URL.applicationSupportDirectory.appending(path: "Rebrab")
    }

    init(owner: HookOwner?, socket: AgentSocket?, helper: URL, support: URL) {
        self.owner = owner
        self.socket = socket
        self.helper = helper
        self.support = support
    }

    func folder(
        for agent: Agent,
        bookmark: Data?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = .homeDirectory
    ) throws -> URL {
        if let bookmark {
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard url.isFileURL else { throw HookProblem.unsafeTarget }
            return url
        }
        let variable = agent == .codex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
        if let path = environment[variable] {
            guard path.hasPrefix("/") else { throw HookProblem.unsafeTarget }
            return URL(filePath: path)
        }
        return home.appending(path: "." + agent.rawValue)
    }

    func installer(for agent: Agent, folder: URL, working: Bool) throws -> AgentHookInstaller {
        guard let owner else { throw HookProblem.unsafePath }
        if owner == .development {
            let path = folder.resolvingSymlinksInPath().path
            for name in [".codex", ".claude"] where URL.homeDirectory.appending(path: name).resolvingSymlinksInPath().path == path {
                throw HookProblem.unsafeTarget
            }
        }
        return AgentHookInstaller(
            spec: HookSpec(owner: owner, agent: agent, helper: helper.path, working: agent == .codex && working),
            folder: folder,
            support: support
        )
    }
}
