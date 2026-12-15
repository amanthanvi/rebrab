//
//  AgentsModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// The Agents module (S9): Claude Code and Codex session status, forwarded by the
/// `rebrab-agent-hook` helper over a user-only Unix socket. It never approves or
/// denies anything for an agent (ADR 0016 §3b).
///
/// A stub until S9: it starts nothing and draws only a placeholder symbol.
@MainActor
public final class AgentsModule: NotchModule {
    public static let moduleID: ModuleID = "agents"

    private var context: NotchModuleContext?

    public init() {}

    public func start(context: NotchModuleContext) throws {
        self.context = context
        context.log(.info, "started (stub)")
    }

    public func stop() {
        context = nil
    }

    public func compactView(for activity: ActivityID, lane _: ActivityLane) -> AnyView? {
        guard activity.module == id else { return nil }
        return AnyView(Image(systemName: "sparkles").foregroundStyle(.white))
    }
}
