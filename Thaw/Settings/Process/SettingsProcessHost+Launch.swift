//
//  SettingsProcessHost+Launch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension SettingsProcessHost {
    /// Starts this app's own executable with the settings argument, its standard input and output piped.
    nonisolated static func launchExecutable(
        arguments: [String],
        onEnd: @escaping @Sendable (Int32) -> Void
    ) throws -> Child {
        guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
        return try launch(executable, arguments: arguments, onEnd: onEnd)
    }

    /// Starts executable with its standard input and output piped. Tests start a harmless tool.
    nonisolated static func launch(
        _ executable: URL,
        arguments: [String],
        onEnd: @escaping @Sendable (Int32) -> Void
    ) throws -> Child {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let toChild = Pipe()
        let fromChild = Pipe()
        process.standardInput = toChild
        process.standardOutput = fromChild
        process.terminationHandler = { ended in onEnd(ended.terminationStatus) }
        try process.run()
        return Child(
            processIdentifier: process.processIdentifier,
            isRunning: { process.isRunning },
            fromChild: fromChild.fileHandleForReading,
            toChild: toChild.fileHandleForWriting
        )
    }
}
