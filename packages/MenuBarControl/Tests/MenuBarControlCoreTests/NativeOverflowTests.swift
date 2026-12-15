import CoreGraphics
import Foundation
import Testing
@testable import MenuBarControlCore

/// macOS's own overflow on a display, from MenuBarAgent's bar read and the chevron probe (M2 S3).
@Suite struct NativeOverflowTests {
    /// The built-in display the captures were taken on, and an external one to its right.
    static let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    static let external = CGRect(x: 1728, y: 0, width: 1920, height: 1080)

    @Test("The recorded full bar: items collapsed behind MenuBarAgent's indicator make the overflow active, its frame the control")
    func theRecordedBarOverflows() throws {
        let snapshot = try FixtureData.snapshot()
        #expect(NativeOverflow.state(of: snapshot, on: Self.main) == .active(controls: [CGRect(x: 1064, y: 0, width: 18, height: 24)]))
        #expect(NativeOverflow.state(of: snapshot, on: Self.external) == nil, "the read is of the main display's bar only")
    }

    @Test("An indicator with nothing collapsed behind it, or no indicator, is no overflow")
    func nothingCollapsedIsNoOverflow() throws {
        let full = try FixtureData.snapshot()
        let indicator = try #require(full.items.first { $0.kind == .overflowIndicator })
        // The same bar with the collapsed items gone: only the Live Activity pill is left of the indicator.
        var roomy = full
        roomy.items.removeAll { $0.isTableItem && $0.frame.minX < indicator.frame.minX }
        #expect(NativeOverflow.state(of: roomy, on: Self.main) == .inactive)
        var noIndicator = full
        noIndicator.items.removeAll { $0.kind == .overflowIndicator }
        #expect(NativeOverflow.state(of: noIndicator, on: Self.main) == .inactive)
    }

    /// Seen live on 2026-11-25: the bar read of an auto-hidden bar lists nothing.
    @Test("An empty read, an auto-hidden bar's, says nothing")
    func anEmptyReadSaysNothing() {
        let hidden = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [])
        #expect(NativeOverflow.state(of: hidden, on: Self.main) == nil)
    }

    /// The probe session's shape (2026-11-25): a fixture's item at x 980 collapsed behind the indicator at 995, with
    /// no window frame in the read, whose items then place it.
    @Test("A read without its window's frame is placed by its items")
    func aReadWithoutItsFrame() {
        let read = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 995, y: 1, width: 18, height: 30), ownerPID: 1,
                      identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1548, y: 0, width: 160, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
        #expect(NativeOverflow.state(of: read, on: Self.main)?.controls == [CGRect(x: 995, y: 1, width: 18, height: 30)])
    }

    @Test("The bar read decides for its display; elsewhere the probe does, and an unfinished sweep is unknown")
    func theDecision() throws {
        let chevron = CGRect(x: 3000, y: 0, width: 18, height: 24)
        #expect(NativeOverflow.state(barRead: .inactive, sweep: .found([chevron])) == .inactive, "MenuBarAgent's own read wins")
        #expect(NativeOverflow.state(barRead: .active(controls: [chevron]), sweep: .none).isActive)
        #expect(NativeOverflow.state(barRead: nil, sweep: .found([chevron])) == .active(controls: [chevron]))
        #expect(NativeOverflow.state(barRead: nil, sweep: .found([])) == .inactive)
        #expect(NativeOverflow.state(barRead: nil, sweep: .none) == .inactive)
        #expect(NativeOverflow.state(barRead: nil, sweep: .unfinished) == .unknown)
        #expect(!NativeOverflow.State.unknown.isActive && NativeOverflow.State.unknown.controls.isEmpty)
    }
}
