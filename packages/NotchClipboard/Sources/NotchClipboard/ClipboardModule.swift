//
//  ClipboardModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import SwiftUI

/// The Clipboard module (S8): opt-in clipboard history, encrypted at rest, read only
/// while Paste from Other Apps is allowed, with paste through Accessibility and its
/// own Quick Search scope (ADR 0016 §3a).
///
/// A stub until S8: it starts nothing and draws only a placeholder symbol.
@MainActor
public final class ClipboardModule: NotchModule {
    public static let moduleID: ModuleID = "clipboard"
    public let permissions: [NotchPermission] = [.pasteboard, .accessibility]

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
        return AnyView(Image(systemName: "doc.on.clipboard").foregroundStyle(.white))
    }
}
