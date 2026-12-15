//
//  DefaultsRegistrationFragmentsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The registered defaults come from one fragment per area. The core merges them, so a key in two fragments
/// would let the order they merge in decide its default.
@Suite("Defaults registration fragments")
struct DefaultsRegistrationFragmentsTests {
    @Test("No key is registered by two fragments")
    func noKeyIsRegisteredTwice() {
        var owner: [Defaults.Key: String] = [:]
        var repeated: [String] = []
        for fragment in Defaults.registrationFragments {
            for key in fragment.values.keys {
                if let first = owner[key] {
                    repeated.append("\(key) is in both \(first) and \(fragment.area)")
                } else {
                    owner[key] = fragment.area
                }
            }
        }
        #expect(repeated.isEmpty, "\(repeated)")
    }

    @Test("Every fragment registers something, and the areas are named once")
    func everyFragmentIsUsed() {
        let fragments = Defaults.registrationFragments
        #expect(!fragments.isEmpty)
        for fragment in fragments {
            #expect(!fragment.values.isEmpty, "\(fragment.area) registers nothing")
        }
        #expect(Set(fragments.map(\.area)).count == fragments.count)
    }
}
