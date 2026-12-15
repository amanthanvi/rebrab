import Foundation
import ObjectiveC

/// Apple's nine system items that an assessment-mode allow-list can keep (MenuBarClientCore's
/// MBSystemItemIdentifier raw values). Every other Apple item (Focus, Live Activities, …) is hidden while
/// assessment mode is active.
public enum AssessmentSystemItem: Int, Sendable, CaseIterable, CustomStringConvertible {
    case battery = 0, bluetooth, clock, displays, keyboard, volume, wifi, screenMirroring, controlCenter

    public var description: String {
        switch self {
        case .battery: "battery"
        case .bluetooth: "bluetooth"
        case .clock: "clock"
        case .displays: "displays"
        case .keyboard: "keyboard"
        case .volume: "volume"
        case .wifi: "wifi"
        case .screenMirroring: "screenMirroring"
        case .controlCenter: "controlCenter"
        }
    }

    public init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.description.lowercased() == name.lowercased() }) else { return nil }
        self = match
    }
}

public enum AssessmentError: Error, Equatable, CustomStringConvertible {
    case unsupported(String)
    case activationFailed(String)
    case timedOut
    /// A newer activation started before this one completed; this one was invalidated.
    case superseded

    public var description: String {
        switch self {
        case .unsupported(let what): "assessment mode is unsupported on this macOS: \(what)"
        case .activationFailed(let reason): "assessment mode activation failed: \(reason)"
        case .timedOut: "assessment mode activation did not complete (invalidated)"
        case .superseded: "a newer assessment mode activation replaced this one"
        }
    }
}

/// MenuBarClientCore's assessment mode: while an assertion is active, the menu bar shows only allow-listed
/// apps and system items. Nothing persists; the assertion ends when invalidated or when this process dies.
///
/// The private classes are looked up at runtime; every missing piece is reported as unsupported.
@MainActor
public final class AssessmentModeController {
    static let frameworkPath = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"
    static let configurationClass = "MBAssessmentModeConfiguration"
    static let assertionClass = "MBAssessmentModeAssertion"
    static let initSelector = "initWithAllowedSystemItems:allowedBundleIdentifiers:"
    static let activateSelector = "activateWithConfiguration:completionHandler:"
    static let invalidateSelector = "invalidate"

    typealias InitFunction = @convention(c) (AnyObject, Selector, NSArray, NSArray) -> Unmanaged<AnyObject>?
    typealias ActivateFunction = @convention(c) (AnyObject, Selector, AnyObject, @escaping @convention(block) (NSError?) -> Void) -> Void
    typealias InvalidateFunction = @convention(c) (AnyObject, Selector) -> Void

    private var current: NSObject?
    /// Assertions whose async activation is still in flight so `invalidate()` tears them down immediately (Sol SF1).
    private var inFlightAssertions: [ObjectIdentifier: NSObject] = [:]
    /// Incremented by every activation; only the newest may become current.
    private var generation = 0
    public private(set) var allowedBundleIDs: [String] = []
    public private(set) var allowedSystemItems: [AssessmentSystemItem] = []

    public init() {}

    /// nil when supported, else what is missing.
    public static var unsupportedReason: String? {
        guard dlopen(frameworkPath, RTLD_NOW) != nil else { return "MenuBarClientCore did not load" }
        guard let configuration = NSClassFromString(configurationClass) as? NSObject.Type else { return "\(configurationClass) missing" }
        guard let assertion = NSClassFromString(assertionClass) as? NSObject.Type else { return "\(assertionClass) missing" }
        guard configuration.instancesRespond(to: NSSelectorFromString(initSelector)) else { return "\(configurationClass).\(initSelector) missing" }
        guard assertion.instancesRespond(to: NSSelectorFromString(activateSelector)) else { return "\(assertionClass).\(activateSelector) missing" }
        guard assertion.instancesRespond(to: NSSelectorFromString(invalidateSelector)) else { return "\(assertionClass).invalidate missing" }
        return nil
    }

    public var isActive: Bool { current != nil }

    /// Activates a new assertion with this allow-list, then invalidates the previous one, so changing the
    /// list never shows everything in between.
    public func activate(allowedBundleIDs: [String], systemItems: [AssessmentSystemItem], timeout: TimeInterval = 3) async throws {
        if let reason = Self.unsupportedReason { throw AssessmentError.unsupported(reason) }
        let configurationType = NSClassFromString(Self.configurationClass) as! NSObject.Type
        let assertionType = NSClassFromString(Self.assertionClass) as! NSObject.Type

        let initSel = NSSelectorFromString(Self.initSelector)
        guard let allocated = configurationType.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let initIMP = configurationType.instanceMethod(for: initSel) else {
            throw AssessmentError.unsupported("cannot create \(Self.configurationClass)")
        }
        let initialize = unsafeBitCast(initIMP, to: InitFunction.self)
        let systemNumbers = systemItems.map { NSNumber(value: $0.rawValue) } as NSArray
        guard let configuration = initialize(allocated, initSel, systemNumbers, allowedBundleIDs as NSArray)?.takeRetainedValue() else {
            throw AssessmentError.unsupported("\(Self.configurationClass) init returned nil")
        }

        let assertion = assertionType.init()
        let activateSel = NSSelectorFromString(Self.activateSelector)
        guard let activateIMP = assertionType.instanceMethod(for: activateSel) else {
            throw AssessmentError.unsupported(Self.activateSelector)
        }
        let activateCall = unsafeBitCast(activateIMP, to: ActivateFunction.self)
        try await activate(assertion, allowedBundleIDs: allowedBundleIDs, systemItems: systemItems, timeout: timeout) { completed in
            activateCall(assertion, activateSel, configuration, completed)
        }
    }

    /// Tracks the assertion from the start of activation through its reply, separately from constructing the native assertion.
    func activate(_ assertion: NSObject, allowedBundleIDs: [String], systemItems: [AssessmentSystemItem], timeout: TimeInterval,
                  begin: (@escaping (NSError?) -> Void) -> Void) async throws {
        generation += 1
        let mine = generation
        let box = AssertionBox(assertion)
        let assertionID = ObjectIdentifier(assertion)
        inFlightAssertions[assertionID] = assertion
        defer { inFlightAssertions.removeValue(forKey: assertionID) }
        let error: String? = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            begin { error in
                if once.claim() {
                    continuation.resume(returning: error.map { "\($0.domain) \($0.code): \($0.localizedDescription)" })
                } else {
                    // Completed after the timeout gave up on it: it must not stay active.
                    Self.invalidate(box.assertion)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                if once.claim() {
                    Self.invalidate(box.assertion)
                    continuation.resume(throwing: AssessmentError.timedOut)
                }
            }
        }
        if let error {
            Self.invalidate(assertion)
            throw AssessmentError.activationFailed(error)
        }
        // A newer activation started while this one was in flight: it is stale and must not land last.
        guard mine == generation else {
            Self.invalidate(assertion)
            throw AssessmentError.superseded
        }
        let previous = current
        current = assertion
        self.allowedBundleIDs = allowedBundleIDs
        self.allowedSystemItems = systemItems
        if let previous { Self.invalidate(previous) }
    }

    public func invalidate() {
        generation += 1
        for pending in inFlightAssertions.values {
            Self.invalidate(pending)
        }
        inFlightAssertions.removeAll()
        if let current { Self.invalidate(current) }
        current = nil
        allowedBundleIDs = []
        allowedSystemItems = []
    }

    static func invalidate(_ assertion: NSObject) {
        let selector = NSSelectorFromString(invalidateSelector)
        guard let imp = type(of: assertion).instanceMethod(for: selector) else { return }
        unsafeBitCast(imp, to: InvalidateFunction.self)(assertion, selector)
    }
}

/// Carries an assertion into a completion block that may run on any thread.
final class AssertionBox: @unchecked Sendable {
    let assertion: NSObject
    init(_ assertion: NSObject) { self.assertion = assertion }
}

/// A flag that can be claimed once, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
