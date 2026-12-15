import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// A write that fails with Access Denied after touching keys comes back wrapped in WriteErrorEvidence (PRF-019). Its retry
/// after the grant is reactivated passes the same live-trust check as a bare refusal's (#434).
@Suite(.serialized) struct EvidenceRetryAuthorizationTests {
    @Test func wrappedAccessDeniedRetryRefusesWhenUnauthorized() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-evidence-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var controller = MenuBarController(
            stateDirectory: directory,
            preferences: InMemoryPreferences([:]),
            home: "/nonexistent",
            lock: testLock,
            requiresGrants: true,
            confirmTimeout: 0.1
        )
        let allowed = RetryFlag(true)
        let reactivations = RetryCounter()
        controller.reactivateGrant = { _ in
            reactivations.increment()
            // Accessibility is revoked while the grant is reactivated, before the retry body runs.
            allowed.set(false)
            return .bookmark(refreshed: true)
        }
        let touched = PositionChange(key: ItemKey("status:com.example.a::A"), from: 200, to: 260)
        let attempts = RetryCounter()
        var thrown: (any Error)?
        do {
            _ = try controller.withAccess(.tracked, authorizeBeforeRetry: {
                if !allowed.get() { throw WriteError.unauthorized("revoked during evidence retry") }
            }) {
                attempts.increment()
                throw WriteErrorEvidence(
                    underlying: PreferenceError.accessDenied(path: "/nonexistent"), planned: [touched], possiblyTouched: [touched]
                )
            }
        } catch {
            thrown = error
        }
        let evidence = try #require(thrown as? WriteErrorEvidence)
        #expect(evidence.underlying as? WriteError == .unauthorized("revoked during evidence retry"))
        #expect(evidence.possiblyTouched == [touched], "the first attempt's evidence is kept")
        #expect(reactivations.current == 1)
        #expect(attempts.current == 1, "the retry body never runs after authorizeBeforeRetry refuses")
    }
}

private final class RetryCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var current: Int { lock.withLock { storage } }
    func increment() { lock.withLock { storage += 1 } }
}

private final class RetryFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func get() -> Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}
