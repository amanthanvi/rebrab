//
//  ModuleEventTrustLogTokenTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import ThawModuleKit

@Suite("Module event channel refusals in public logs")
struct ModuleEventTrustLogTokenTests {
    @Test("A known refusal is logged as it is, a signature status by its number, and anything else as other")
    func refusalTokens() {
        for token in ModuleEventTrust.refusalLogTokens {
            #expect(ModuleEventTrust.refusalLogToken(token) == token)
        }
        #expect(ModuleEventTrust.refusalLogToken("signature-invalid(-67050)") == "signature-invalid(-67050)")
        #expect(ModuleEventTrust.refusalLogToken("code-not-found(-67068)") == "code-not-found(-67068)")
        #expect(ModuleEventTrust.refusalLogToken("signature-invalid(/Users/someone/Evil.app)") == "other")
        #expect(ModuleEventTrust.refusalLogToken("code-not-found()") == "other")
        #expect(ModuleEventTrust.refusalLogToken("/Users/someone/Library/Modules/Scripts.app") == "other")
        #expect(ModuleEventTrust.refusalLogToken("") == "other")
    }

    @Test("Every refusal the trust checks name is a known token")
    func everyNamedRefusalIsKnown() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ThawModuleKit")
        var named: Set<String> = []
        for name in [
            "ModuleEventTrust.swift", "AnchoredTeam.swift", "ModuleEventServer+Configuration.swift", "ModuleEventClient+Configuration.swift",
        ] {
            let source = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            for pattern in [#"\.deny\("([a-z-]+)"\)"#, #"\?\? "([a-z-]+)"\)"#, #"refusalReason(?::| =) "([a-z-]+)""#] {
                let regex = try NSRegularExpression(pattern: pattern)
                for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                    if let range = Range(match.range(at: 1), in: source) { named.insert(String(source[range])) }
                }
            }
        }
        #expect(named.count >= 20, "Found \(named.count) named refusals")
        #expect(named.subtracting(ModuleEventTrust.refusalLogTokens).isEmpty, "Unknown: \(named.subtracting(ModuleEventTrust.refusalLogTokens).sorted())")
    }

    @Test("Decisions and outcomes log their refusal as a token")
    func decisionTokens() {
        #expect(ModuleEventTrust.Decision.allow(.scripts).logToken == "allow")
        #expect(ModuleEventTrust.Decision.deny("peer-pid-mismatch-with-tracked").logToken == "peer-pid-mismatch-with-tracked")
        #expect(ModuleEventTrust.ClientDecision.deny("/tmp/elsewhere").logToken == "other")
        #expect(ModuleEventServer.PeerAuthOutcome.deny("signature-invalid(-67050)").logToken == "signature-invalid(-67050)")
    }
}
