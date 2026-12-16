//
//  LegacySystemUIServerIdentityTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import Foundation
@testable import MenuBarModel
import Testing

@Suite("Legacy SystemUIServer identity")
struct LegacySystemUIServerIdentityTests {
    private func identity(
        namespace: MenuBarItemTag.Namespace = .systemUIServer,
        identifier: String? = nil,
        accessibilityDescription: String? = nil,
        axTitle: String? = nil
    ) -> String? {
        MenuBarItemTag.legacySystemUIServerIdentity(
            namespace: namespace,
            identifier: identifier,
            accessibilityDescription: accessibilityDescription,
            axTitle: axTitle
        )
    }

    @Test func anonymousExtrasAndUnrelatedIdentifiersStayUnidentified() {
        #expect(identity() == nil)
        #expect(identity(identifier: "", accessibilityDescription: "", axTitle: "") == nil)
        #expect(identity(identifier: "Item-0") == nil)
        #expect(identity(identifier: "unknown", axTitle: "Time Machine") == nil)
        #expect(identity(identifier: "not.TimeMachine.TMMenuExtraHost") == nil)
    }

    @Test func stableNamesDistinguishSiblingExtras() {
        #expect(identity(identifier: "com.apple.menuextra.vpn") == "com.apple.menuextra.vpn")
        #expect(identity(accessibilityDescription: "VPN") == "com.apple.menuextra.vpn")
        #expect(identity(accessibilityDescription: "Siri") == "Siri")
        #expect(identity(axTitle: "Time Machine") == MenuBarItemTag.timeMachine.title)
        #expect(identity(identifier: "TimeMachineMenuExtra.TMMenuExtraHost") == MenuBarItemTag.timeMachine.title)
        #expect(identity(identifier: "TimeMachine.TMMenuExtraHost") == MenuBarItemTag.timeMachine.title)
        #expect(identity(identifier: "com.apple.menuextra.vpn", axTitle: "Time Machine") == "UnidentifiedSystemExtra")
        #expect(identity(identifier: "com.apple.menuextra.TimeMachine", accessibilityDescription: "VPN") == "UnidentifiedSystemExtra")
    }

    @Test("Other hosts are never mapped to Time Machine")
    func otherNamespacesUntouched() {
        #expect(identity(namespace: .menuBarAgent) == nil)
        #expect(identity(namespace: .string("com.example.app")) == nil)
        #expect(identity(namespace: .controlCenter) == nil)
    }
}

@Suite("SystemUIServer display names")
struct SystemUIServerDisplayNameTests {
    @Test("Time Machine keeps its name when its live title is a bare Item-0")
    func timeMachineFromTheTag() {
        #expect(MenuBarItem.systemUIServerDisplayName(title: "Item-0", tagTitle: MenuBarItemTag.timeMachine.title) == "Time Machine")
        #expect(MenuBarItem.systemUIServerDisplayName(title: "com.apple.menuextra.TimeMachine", tagTitle: "Item-0") == "Time Machine")
    }

    @Test("A Time Machine item with no source process is still named from its tag")
    func timeMachineWithoutSourcePID() {
        let item = MenuBarItem(
            tag: .timeMachine,
            windowID: 1,
            ownerPID: 0,
            sourcePID: nil,
            bounds: .zero,
            title: "Item-0",
            isOnScreen: false
        )
        #expect(item.autoDetectedName == "Time Machine")
    }

    @Test("Other SystemUIServer items keep their own title")
    func otherItems() {
        #expect(MenuBarItem.systemUIServerDisplayName(title: "Siri", tagTitle: "Siri") == "Siri")
        #expect(MenuBarItem.systemUIServerDisplayName(title: "Item-1", tagTitle: "com.apple.menuextra.vpn") == "VPN")
    }
}
