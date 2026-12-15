//
//  AllowedActionCache.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Remembers whether an action is allowed for a few seconds, so the editor's view body, which runs on every
/// keystroke anywhere in it, doesn't look at the file system each time. The decision to run an action is
/// never made from here: ActionRunner asks ActionPolicy again where it runs.
@MainActor
enum AllowedActionCache {
    private static var answers: [String: (allowed: Bool, at: Date)] = [:]
    static let lifetime: TimeInterval = 3

    static func isAllowed(_ action: WidgetAction, now: Date = Date(), ask: (WidgetAction) -> Bool = { ActionPolicy.isAllowed($0) }) -> Bool {
        let key = "\(action.kind)\u{0}\(action.target)"
        if let known = answers[key], now.timeIntervalSince(known.at) < lifetime { return known.allowed }
        let allowed = ask(action)
        answers[key] = (allowed, now)
        if answers.count > 200 { answers = answers.filter { now.timeIntervalSince($0.value.at) < lifetime } }
        return allowed
    }
}
