//
//  NotchPermissionAccessTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreBluetooth
import CoreLocation
import CoreServices
import EventKit
import IOKit.hid
import Testing
@testable import Thaw

/// The raw system answers each map to the status a notch module sees, without asking the system.
@MainActor
struct NotchPermissionAccessTests {
    @Test
    func `location reads not asked, denied or granted`() throws {
        #expect(NotchPermissionAccess.status(location: .notDetermined) == .notAsked)
        #expect(NotchPermissionAccess.status(location: .restricted) == .denied)
        #expect(NotchPermissionAccess.status(location: .denied) == .denied)
        #expect(NotchPermissionAccess.status(location: .authorizedAlways) == .granted)
        let future = try #require(CLAuthorizationStatus(rawValue: 99))
        #expect(NotchPermissionAccess.status(location: future) == .unknown)
    }

    @Test
    func `write-only calendar access counts as denied, because it returns no events`() throws {
        #expect(NotchPermissionAccess.status(calendars: .notDetermined) == .notAsked)
        #expect(NotchPermissionAccess.status(calendars: .fullAccess) == .granted)
        #expect(NotchPermissionAccess.status(calendars: .writeOnly) == .denied)
        #expect(NotchPermissionAccess.status(calendars: .denied) == .denied)
        #expect(NotchPermissionAccess.status(calendars: .restricted) == .denied)
        let future = try #require(EKAuthorizationStatus(rawValue: 99))
        #expect(NotchPermissionAccess.status(calendars: future) == .unknown)
    }

    @Test
    func `bluetooth is granted only when allowed always`() {
        #expect(NotchPermissionAccess.status(bluetooth: .notDetermined) == .notAsked)
        #expect(NotchPermissionAccess.status(bluetooth: .allowedAlways) == .granted)
        #expect(NotchPermissionAccess.status(bluetooth: .denied) == .denied)
        #expect(NotchPermissionAccess.status(bluetooth: .restricted) == .denied)
    }

    @Test
    func `input monitoring's unknown means not asked yet`() {
        #expect(NotchPermissionAccess.status(inputMonitoring: kIOHIDAccessTypeGranted) == .granted)
        #expect(NotchPermissionAccess.status(inputMonitoring: kIOHIDAccessTypeDenied) == .denied)
        #expect(NotchPermissionAccess.status(inputMonitoring: kIOHIDAccessTypeUnknown) == .notAsked)
        #expect(NotchPermissionAccess.status(inputMonitoring: IOHIDAccessType(rawValue: 99)) == .unknown)
    }

    @Test
    func `only Allow lets Clipboard History read other apps' copies`() throws {
        #expect(NotchPermissionAccess.status(pasteboard: .alwaysAllow) == .granted)
        #expect(NotchPermissionAccess.status(pasteboard: .alwaysDeny) == .denied)
        #expect(NotchPermissionAccess.status(pasteboard: .ask) == .notAsked)
        #expect(NotchPermissionAccess.status(pasteboard: .default) == .notAsked)
        let future = try #require(NSPasteboard.AccessBehavior(rawValue: 99))
        #expect(NotchPermissionAccess.status(pasteboard: future) == .unknown)
    }

    @Test
    func `automation answers map to a status, and a missing app says nothing`() {
        #expect(NotchPermissionAccess.status(automation: noErr) == .granted)
        #expect(NotchPermissionAccess.status(automation: OSStatus(errAEEventNotPermitted)) == .denied)
        #expect(NotchPermissionAccess.status(automation: OSStatus(errAEEventWouldRequireUserConsent)) == .notAsked)
        #expect(NotchPermissionAccess.status(automation: OSStatus(procNotFound)) == .unknown)
        #expect(NotchPermissionAccess.status(automation: -1) == .unknown)
    }

    @Test
    func `a yes or no permission reads not granted as not asked`() {
        #expect(NotchPermissionAccess.status(granted: true) == .granted)
        #expect(NotchPermissionAccess.status(granted: false) == .notAsked)
    }

    @Test
    func `every kind opens its own Privacy & Security page`() throws {
        var anchors = Set<String>()
        for kind in NotchPermissionKind.allCases {
            let url = try #require(kind.settingsURL, "\(kind) has no settings page")
            #expect(url.scheme == "x-apple.systempreferences")
            let anchor = try #require(url.query)
            #expect(anchor.hasPrefix("Privacy_"))
            anchors.insert(anchor)
        }
        #expect(anchors.count == NotchPermissionKind.allCases.count, "two kinds share a page")
        #expect(NotchPermissionKind.pasteboard.settingsURL?.query == "Privacy_Pasteboard")
        #expect(NotchPermissionKind.inputMonitoring.settingsURL?.query == "Privacy_ListenEvent")
    }

    @Test
    func `only the notch keys are notch kinds, and Automation has no single permission`() {
        #expect(NotchPermissionKind(AppPermissions.PermissionKey.fullDiskAccess) == nil)
        #expect(NotchPermissionKind(AppPermissions.PermissionKey.controlCenterAppList) == nil)
        #expect(NotchPermissionKind(AppPermissions.PermissionKey.location) == .location)
        #expect(NotchPermissionKind(AppPermissions.PermissionKey.pasteboard) == .pasteboard)
        #expect(NotchPermissionKind.automation.permission == nil)
        #expect(NotchPermissionKind.calendars.permission == .calendars)
    }

    @Test
    func `Privacy lists each notch permission once, with Automation once for every app`() {
        let kinds = NotchPermissionsSection.rows.map(\.kind)
        #expect(Set(kinds).count == kinds.count)
        #expect(Set(kinds) == NotchModuleRegistry.current.permissions)
        #expect(NotchPermissionsSection.rows.allSatisfy { !$0.title.isEmpty && !$0.askedBy.isEmpty })
    }

    @Test
    func `the status words never claim more than the system says`() {
        #expect(String(localized: NotchPermissionsSection.statusText(.granted, kind: .automation)) == "Asked per app")
        #expect(String(localized: NotchPermissionsSection.statusText(nil, kind: .automation)) == "Asked per app")
        #expect(String(localized: NotchPermissionsSection.statusText(.notAsked, kind: .screenRecording)) == "Not granted")
        #expect(String(localized: NotchPermissionsSection.statusText(.denied, kind: .location)) == "Not allowed")
        #expect(String(localized: NotchPermissionsSection.statusText(.notAsked, kind: .calendars)) == "Not asked yet")
        #expect(String(localized: NotchPermissionsSection.statusText(.unknown, kind: .pasteboard)) == "Unknown")
        #expect(String(localized: NotchPermissionsSection.statusText(nil, kind: .bluetooth)) == "Unknown")
    }
}
