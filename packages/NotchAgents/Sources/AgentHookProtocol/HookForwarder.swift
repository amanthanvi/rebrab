//
//  HookForwarder.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin

package enum HookForwarder {
    /// Forward at most one status, then keep draining until EOF. The caller sets
    /// the process-wide watchdog before opening the connection or reading input.
    package static func forward(_ invocation: HookInvocation?, to endpoint: AgentSocket?, input: Int32) {
        var socket = endpoint?.connectToListener()
        defer { if let socket { close(socket) } }
        var frame = HookFrame()
        var buffer = [UInt8](repeating: 0, count: 16384)
        var source = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
        while poll(&source, 1, 300) > 0 {
            let count = read(input, &buffer, buffer.count)
            guard count > 0 else { break }
            if let connection = socket, let data = frame.append(buffer.prefix(count)), let signal = invocation?.signal(from: data) {
                AgentSocket.send(signal, to: connection)
                shutdown(connection, SHUT_WR)
                close(connection)
                socket = nil
            }
        }
    }
}
