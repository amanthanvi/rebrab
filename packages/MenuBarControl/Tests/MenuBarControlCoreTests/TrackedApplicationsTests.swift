import Foundation
import Testing
@testable import MenuBarControlCore

@Suite struct TrackedApplicationsTests {
    @Test func decodesTheRecordedValue() throws {
        let tracked = try TrackedApplications(plist: FixtureData.trackedPlist())
        #expect(tracked.isWrapped)
        #expect(tracked.pairs.count == 38)
        #expect(tracked.bundleIDs.count == 38)
        #expect(tracked.isAllowed(bundleID: "com.example.tracked43") == false)
        #expect(tracked.isAllowed(bundleID: "com.example.tracked03") == true)
        #expect(tracked.isAllowed(bundleID: "com.example.unknown") == nil)
    }

    @Test func roundTripsExactly() throws {
        let tracked = try TrackedApplications(plist: FixtureData.trackedPlist())
        let again = try TrackedApplications(plist: tracked.plist())
        #expect(again == tracked)
        guard case .data = try tracked.plist() else { Issue.record("must stay wrapped in Data"); return }
    }

    @Test func setAllowedChangesOnlyThatField() throws {
        let original = try TrackedApplications(plist: FixtureData.trackedPlist())
        var tracked = original
        let previous = try tracked.setAllowed(false, bundleID: "com.example.tracked03")
        #expect(previous == true)
        let decoded = try TrackedApplications(plist: tracked.plist())
        #expect(decoded.isAllowed(bundleID: "com.example.tracked03") == false)
        for (before, after) in zip(original.pairs, decoded.pairs) {
            #expect(before.key == after.key)
            if before.bundleID == "com.example.tracked03" {
                var fields = before.value.dictionaryValue!
                fields["isAllowed"] = .bool(false)
                #expect(after.value == .dictionary(fields))
            } else {
                #expect(before.value == after.value)
            }
        }
    }

    @Test func preservesUnknownKeysAndFields() throws {
        let unknownKey = PlistValue.dictionary(["adhocBinary": .dictionary(["_0": .dictionary(["relative": .string("file:///tmp/x")])])])
        let pairs = [
            TrackedApplications.Pair(key: .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]),
                                     value: .dictionary(["isAllowed": .bool(true), "futureField": .integer(7),
                                                         "location": .dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])])])),
            TrackedApplications.Pair(key: unknownKey, value: .dictionary(["isAllowed": .bool(false), "other": .data(Data([1, 2]))])),
        ]
        var tracked = TrackedApplications(pairs: pairs)
        try tracked.setAllowed(false, bundleID: "com.example.a")
        let decoded = try TrackedApplications(plist: tracked.plist())
        #expect(decoded.pairs[0].value.dictionaryValue?["futureField"] == .integer(7))
        #expect(decoded.pairs[1] == pairs[1])
        #expect(decoded.pairs[1].bundleID == nil)
    }

    @Test func refusesUntrackedApps() throws {
        var tracked = try TrackedApplications(plist: FixtureData.trackedPlist())
        #expect(throws: TrackedApplications.CodecError.notTracked("com.example.none")) {
            try tracked.setAllowed(false, bundleID: "com.example.none")
        }
    }

    @Test func keepsABareArrayBare() throws {
        let bare = PlistValue.array([.dictionary(["bundle": .dictionary(["_0": .string("com.example.a")])]), .dictionary(["isAllowed": .bool(true)])])
        var tracked = try TrackedApplications(plist: bare)
        #expect(!tracked.isWrapped)
        try tracked.setAllowed(false, bundleID: "com.example.a")
        guard case .array = try tracked.plist() else { Issue.record("must stay a bare array"); return }
    }

    @Test func rejectsMalformedValues() throws {
        #expect(throws: TrackedApplications.CodecError.oddLength(1)) { try TrackedApplications(plist: .array([.string("x")])) }
        #expect(throws: TrackedApplications.CodecError.notAnArray) { try TrackedApplications(plist: .string("x")) }
        #expect(try TrackedApplications(plist: nil).pairs.isEmpty)
    }
}
