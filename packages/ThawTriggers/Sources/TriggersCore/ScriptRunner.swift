//
//  ScriptRunner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Reads a trigger's script using the module command runner, so cancellation stops its process group.
public enum ScriptRunner {
    public static func run(_ script: ScriptCondition) async -> ScriptReading {
        guard script.selection?.allows(script.path) == true else { return .failed }
        let arguments = HookScript.appleScriptExtensions.contains((script.path as NSString).pathExtension.lowercased())
            ? ["/usr/bin/osascript", script.path] : [script.path]
        guard let text = await output(of: arguments, timeout: script.clampedTimeout) else { return .failed }
        return ScriptCondition.isYes(output: text) ? .yes : .no
    }

    /// A command's output, or nil when it fails, exceeds its limits or is cancelled.
    public static func output(of arguments: [String], timeout: TimeInterval) async -> String? {
        await BoundedCommand.run(arguments, timeout: timeout, outputLimit: ScriptCondition.outputLimit)
    }
}
