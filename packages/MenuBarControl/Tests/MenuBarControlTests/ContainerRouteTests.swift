import CoreFoundation
import Foundation
import Testing
@testable import MenuBarControl

/// The position table goes through public CFPreferences calls on its plist's path; trackedApplications keeps
/// the private container calls (ADR 0014, register).
@Suite struct ContainerRouteTests {
    @Test func theTableTakesThePublicPathAndNeedsNoPrivateCall() {
        let table = PreferenceContainer.menuBar(home: "/Users/someone")
        #expect(ContainerPreferences.usesPublicPath(table))
        #expect(ContainerPreferences.unsupportedReason(for: table) == nil)
        #expect(ContainerPreferences.pathDomain(table) as String
            == "/Users/someone/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar")
    }

    @Test func controlCenterKeepsThePrivateCalls() {
        let tracked = PreferenceContainer.controlCenter(home: "/Users/someone")
        #expect(!ContainerPreferences.usesPublicPath(tracked))
        #expect(ContainerPreferences.unsupportedReason(for: tracked) == ContainerPreferences.unsupportedReason)
    }
}
