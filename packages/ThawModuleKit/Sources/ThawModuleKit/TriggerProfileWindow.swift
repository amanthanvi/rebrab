//
//  TriggerProfileWindow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// How long a profile switch Triggers asked for stays open, on both sides (PRF-019). Triggers counts an unanswered
/// request as in force for this long, and Rebrab drops a trigger's readable-settle retry once it has waited this long,
/// sending the superseded reply. It is 180 s, not 10 s, because an arrangement apply waits for its backup, the spacing
/// wave and the repair lane before it can answer, and its one retry waits for the bar to be readable again.
public enum TriggerProfileWindow {
    public static let seconds: TimeInterval = 180
}
