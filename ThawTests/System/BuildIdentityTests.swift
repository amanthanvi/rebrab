//
//  BuildIdentityTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Security
import Testing
@testable import Thaw

/// Whatever build runs the tests, its identifiers agree with each other: an unsigned build carries the
/// test identity throughout and a signed one never does.
@Suite("Build identity")
struct BuildIdentityTests {
    /// True when the running app carries no Team ID, as every build with CODE_SIGNING_ALLOWED=NO. Read
    /// from the code signature, not from the bundle identifier the tests check.
    private var isUnsigned: Bool {
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let information = information as? [String: Any]
        else { return true }
        return information[kSecCodeInfoTeamIdentifier as String] == nil
    }

    private var isTestIdentity: Bool {
        Constants.bundleIdentifier == SingleInstanceRule.testBundleIdentifier
    }

    @Test("A build is the test identity exactly when it is unsigned")
    func identityFollowsSigning() {
        #expect(isTestIdentity == isUnsigned, "\(Constants.bundleIdentifier), unsigned: \(isUnsigned)")
    }

    @Test("The bundle identifier, name, URL scheme and lock file belong to one build")
    func identifiersAgree() {
        #expect(Constants.urlScheme == (isTestIdentity ? "rebrab-test" : "rebrab"))
        #expect(Constants.displayName.hasSuffix(" Test") == isTestIdentity)
        #expect(InstanceLock.defaultURL.lastPathComponent == (isTestIdentity ? "Thaw.test.instance.lock" : "Thaw.instance.lock"))
        #expect(!SingleInstanceRule.isThawApp(bundleIdentifier: SingleInstanceRule.testBundleIdentifier))
    }

    @Test("An unsigned test build never uses a signed app's identifier")
    func testBuildIsApart() {
        guard isUnsigned else { return }
        #expect(Constants.bundleIdentifier != SingleInstanceRule.baseBundleIdentifier)
        #expect(!Constants.bundleIdentifier.hasPrefix(SingleInstanceRule.baseBundleIdentifier + "."))
    }

    @Test("The URL scheme comes from the bundle, and without a declaration from the bundle identifier")
    func urlSchemeSources() {
        let declared: [[String: Any]] = [["CFBundleURLSchemes": ["Rebrab-Custom"]]]
        #expect(Constants.urlScheme(declaredIn: declared, bundleIdentifier: "com.amanthanvi.rebrab") == "rebrab-custom")
        #expect(Constants.urlScheme(declaredIn: nil, bundleIdentifier: "com.amanthanvi.rebrab") == "rebrab")
        #expect(Constants.urlScheme(declaredIn: [], bundleIdentifier: "com.amanthanvi.rebrab.dev") == "rebrab")
        #expect(Constants.urlScheme(declaredIn: [[:]], bundleIdentifier: SingleInstanceRule.testBundleIdentifier) == "rebrab-test")
    }
}
