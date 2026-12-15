import CoreGraphics

/// macOS's own overflow on one display (M2 S3: the section controller's `isNativeOverflowActive` and
/// `nativeOverflowControlBounds`), decided from MenuBarAgent's bar read and the chevron probe.
///
/// The bar read is MenuBarAgent's own account of the bar it draws, but `MenuBarAgentReader` reads one bar (the
/// display with the menu bar), and an auto-hidden bar's read lists nothing.
/// The probe hit-tests any display's strip for the chevron,
/// and says when it couldn't finish. So a read that speaks for the display decides; otherwise the probe does.
///
/// While the bar is auto-hidden, MenuBarAgent keeps a second AX window that still holds the full bar (#53's research
/// note); the reader takes the first, empty one. Nothing here reads that second window: a hidden bar draws no
/// overflow, and the order writer mustn't trust such a read either (HiddenBarGate), so the probe answers then.
public enum NativeOverflow {
    public enum State: Equatable, Sendable {
        /// Items are collapsed into the overflow; the overflow control's frames, in CG-global coordinates.
        case active(controls: [CGRect])
        case inactive
        /// Nothing could tell: no read of this display, and a probe that didn't finish.
        case unknown

        public var isActive: Bool {
            if case .active = self { return true }
            return false
        }

        public var controls: [CGRect] {
            if case let .active(controls) = self { return controls }
            return []
        }
    }

    /// What the chevron probe found on a display's strip (MenuBarModel's `NativeOverflowReading`, which this
    /// package doesn't link).
    public enum Sweep: Equatable, Sendable {
        case found([CGRect])
        /// Swept in full; no chevron.
        case none
        /// The sweep didn't finish, so it says nothing.
        case unfinished
    }

    /// What one bar read says about displayBounds, or nil when it says nothing about it: an empty read (an
    /// auto-hidden bar's), or a read of another display's bar. Active when MenuBarAgent draws its overflow indicator
    /// and a table item sits left of it, collapsed into the overflow (ItemResolver.isInOverflow); inactive when it
    /// draws no indicator, or one with nothing collapsed behind it.
    public static func state(of snapshot: MenuBarSnapshot, on displayBounds: CGRect) -> State? {
        guard !snapshot.items.isEmpty, let bar = barFrame(of: snapshot), speaks(for: displayBounds, bar: bar) else { return nil }
        let indicators = snapshot.items.filter { $0.kind == .overflowIndicator && $0.frame.width > 0 }
        let cut = ItemResolver.overflowCut(of: snapshot)
        guard !indicators.isEmpty, snapshot.items.contains(where: { ItemResolver.isInOverflow($0, overflowCut: cut) }) else { return .inactive }
        return .active(controls: indicators.map(\.frame))
    }

    /// The decision for one display: the bar read's answer when it has one, else the probe's.
    public static func state(barRead: State?, sweep: Sweep) -> State {
        if let barRead { return barRead }
        switch sweep {
        case let .found(frames): return frames.isEmpty ? .inactive : .active(controls: frames)
        case .none: return .inactive
        case .unfinished: return .unknown
        }
    }

    /// The bar the read is of: its window's frame, else the span of its items.
    private static func barFrame(of snapshot: MenuBarSnapshot) -> CGRect? {
        if let frame = snapshot.barFrame, !frame.isEmpty { return frame }
        let frames = snapshot.items.map(\.frame).filter { !$0.isEmpty }
        return frames.dropFirst().reduce(frames.first) { $0?.union($1) }
    }

    /// A bar belongs to the display holding its horizontal middle, with its top at the display's top.
    private static func speaks(for displayBounds: CGRect, bar: CGRect) -> Bool {
        displayBounds.minX <= bar.midX && bar.midX < displayBounds.maxX && abs(bar.minY - displayBounds.minY) < 1
    }
}
