//
//  ControlGreetingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import RebrabCtlProtocol
import Testing

struct ControlGreetingTests {
    private let nonce = "0123456789abcdef0123456789abcdef"

    @Test("The greeting preserves the build's scheme and all 128 nonce bits")
    func greeting() throws {
        let schemes: [(ControlGreeting.Scheme, String)] = [(.rebrab, "rebrab"), (.test, "rebrab-test")]
        for (scheme, word) in schemes {
            let greeting = try #require(ControlGreeting(scheme: scheme, nonce: nonce))
            let line = Data("REBRABCTL 1 \(word) \(nonce)\n".utf8)
            #expect(greeting.encoded == line)
            #expect(ControlGreeting(decoding: line) == greeting)
            #expect(line.count <= ControlGreeting.maximumBytes)
        }
    }

    @Test("Only the canonical lowercase nonce is accepted on either side")
    func invalidNonce() {
        let short = String(nonce.dropLast())
        for bad in ["", short, nonce + "0", nonce.uppercased(), short + "g", short + "\0", short + " "] {
            #expect(ControlGreeting(scheme: .rebrab, nonce: bad) == nil)
            #expect(ControlGreeting(decoding: Data("REBRABCTL 1 rebrab \(bad)\n".utf8)) == nil)
        }
    }

    @Test("The longest greeting fits exactly and only one complete version 1 line is valid")
    func framing() {
        let line = "REBRABCTL 1 rebrab-test \(nonce)\n"
        #expect(line.utf8.count == ControlGreeting.maximumBytes)
        for bad in [
            "", "\n", String(line.dropLast()), line + "\n", line + line,
            "REBRABCTL 2 rebrab \(nonce)\n", "REBRABCTL 01 rebrab \(nonce)\n",
            "REBRABCTL 1 https \(nonce)\n", "REBRABCTL 1  rebrab \(nonce)\n",
            "REBRABCTL 1 rebrab \(nonce) x\n", "REBRABCTL 1 rebrab \(nonce)\r\n",
            "REBRABCTL 1 rebrab\t\(nonce)\n", "rebrabctl 1 rebrab \(nonce)\n",
        ] {
            #expect(ControlGreeting(decoding: Data(bad.utf8)) == nil)
        }
    }
}
