//
//  ThawBarEmptyMessageTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #282: the Rebrab Bar and the Always Hidden panel said "Nothing in … yet." while the record held members whose apps had
/// quit. They say so now, and only when it is true.
///
/// #69: they said it too while the record held members whose apps run but whose items Rebrab has never seen, so has nothing
/// of to list (`AlwaysHiddenPanelListingTests.neverSeenItemHasNothingToList`). They say the items show once Rebrab has seen
/// them.
@MainActor
@Suite("An empty bar says when its members' apps aren't running, or when Rebrab hasn't seen its members")
struct ThawBarEmptyMessageTests {
    private let suites = ScratchSuites(prefix: "ThawBarEmptyMessage")
    private static let record: [String: MenuBarSectionName] = ["com.x:X": .hidden, "com.y:Y": .alwaysHidden]
    private static let other: Set<String> = ["com.z:Z"]

    private static func read(_ bundles: [String]) -> RunningApplicationSnapshot {
        .make(bundles.enumerated().map { .init(pid: 100_000 + pid_t($0.offset), bundleIdentifier: $0.element, localizedName: $0.element) })
    }

    private func absent(
        _ section: MenuBarSection.Name = .hidden,
        record: [String: MenuBarSectionName] = ThawBarEmptyMessageTests.record,
        alwaysHidden: Bool = true,
        published: Set<String> = ThawBarEmptyMessageTests.other,
        running: RunningApplicationSnapshot? = ThawBarEmptyMessageTests.read(["com.z"]),
        own: Set<String> = []
    ) -> Bool {
        ThawBarItems.allMembersAbsent(
            in: section, assignment: record, allowsAlwaysHidden: alwaysHidden, published: published, running: running, ownBundleIDs: own
        )
    }

    private func unseen(
        _ section: MenuBarSection.Name = .hidden,
        record: [String: MenuBarSectionName] = ThawBarEmptyMessageTests.record,
        alwaysHidden: Bool = true,
        published: Set<String> = ThawBarEmptyMessageTests.other
    ) -> Bool {
        ThawBarItems.noMemberPublished(in: section, assignment: record, allowsAlwaysHidden: alwaysHidden, published: published)
    }

    /// What the bar says for section with nothing listed, from both claims as the live app makes them.
    private func message(
        _ section: MenuBarSection.Name,
        record: [String: MenuBarSectionName] = ThawBarEmptyMessageTests.record,
        published: Set<String> = ThawBarEmptyMessageTests.other,
        running: [String]
    ) -> String {
        text(ThawBarItems.emptyMessage(
            for: section,
            listingUnknown: false,
            membersAbsent: absent(section, record: record, published: published, running: Self.read(running)),
            membersUnseen: unseen(section, record: record, published: published)
        ))
    }

    private func text(_ message: LocalizedStringResource) -> String { String(localized: message) }

    private static let alwaysHiddenUnseen = "Always Hidden's items show here once Rebrab has seen them in the menu bar."
    private static let hiddenUnseen = "Hidden's items show here once Rebrab has seen them in the menu bar."

    // MARK: The copy

    @Test("The copy: each section says its apps aren't running, and the plain messages stay")
    func copy() {
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: false, membersAbsent: true)) == "The apps in Always Hidden aren't running.")
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, membersAbsent: true)) == "The apps in Hidden aren't running.")
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: false, membersUnseen: true)) == Self.alwaysHiddenUnseen)
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, membersUnseen: true)) == Self.hiddenUnseen)
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: false)) == "Nothing in Always Hidden yet.")
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false)) == "Nothing in Hidden yet.")
    }

    @Test("Each message under its condition: no members, members whose apps aren't running, members Rebrab hasn't seen")
    func messagePerCondition() {
        let sections: [(MenuBarSection.Name, String, String, String)] = [
            (.alwaysHidden, "The apps in Always Hidden aren't running.", Self.alwaysHiddenUnseen, "Nothing in Always Hidden yet."),
            (.hidden, "The apps in Hidden aren't running.", Self.hiddenUnseen, "Nothing in Hidden yet."),
        ]
        for (section, absentText, unseenText, plain) in sections {
            #expect(message(section, record: [:], running: ["com.z"]) == plain, "no members: \(section)")
            #expect(message(section, running: ["com.z"]) == absentText, "no member's app runs: \(section)")
            #expect(message(section, running: ["com.z", "com.x", "com.y"]) == unseenText, "their apps run, none published: \(section)")
            #expect(message(section, published: ["com.x:X", "com.y:Y"], running: ["com.z", "com.x", "com.y"]) == plain, "published: \(section)")
        }
    }

    // MARK: Precedence, per section

    @Test("Hidden: can't read, then the » menu, then the apps; Always Hidden never looks at the overflow flags")
    func precedence() {
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: true, unnamedFolds: true, membersAbsent: true)) == "Can't read the menu bar right now.")
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, unnamedFolds: true, membersAbsent: true)) == "Open the items that don't fit from macOS's » menu.")
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: true, membersAbsent: true)) == "The apps in Always Hidden aren't running.")
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: false, unnamedFolds: true, membersAbsent: true)) == "The apps in Always Hidden aren't running.")
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: true)) == "Nothing in Always Hidden yet.")
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: false, unnamedFolds: true)) == "Nothing in Always Hidden yet.")
    }

    @Test("Unseen members come after Hidden's overflow messages and after the apps not running; Always Hidden still ignores the flags")
    func unseenPrecedence() {
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: true, membersUnseen: true)) == "Can't read the menu bar right now.")
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, unnamedFolds: true, membersUnseen: true)) == "Open the items that don't fit from macOS's » menu.")
        #expect(text(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, membersAbsent: true, membersUnseen: true)) == "The apps in Hidden aren't running.")
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: false, membersAbsent: true, membersUnseen: true)) == "The apps in Always Hidden aren't running.")
        #expect(text(ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: true, unnamedFolds: true, membersUnseen: true)) == Self.alwaysHiddenUnseen)
    }

    // MARK: The claim, condition by condition

    @Test("It's claimed when every member is an app's key, none is published and the latest read lists none of their apps")
    func claimed() {
        #expect(absent(.hidden))
        #expect(absent(.alwaysHidden))
    }

    @Test("(a) Before any publication the cache is empty, so nothing is claimed")
    func emptyPublishedCache() {
        #expect(!absent(published: []))
    }

    @Test("(b) A section with no recorded members claims nothing; Always Hidden's members count in Hidden while it is off")
    func recordedMembers() {
        #expect(!absent(.visible))
        #expect(!absent(.hidden, record: [:]))
        #expect(absent(.hidden, alwaysHidden: false), "X is Hidden's, and Y is counted in it")
        #expect(!absent(.alwaysHidden, alwaysHidden: false), "no member is Always Hidden's")
        #expect(absent(.hidden, record: ["com.y:Y": .alwaysHidden], alwaysHidden: false))
    }

    @Test("(c) A host's or Rebrab's own member, or a key with no app in it, means no claim")
    func memberKinds() {
        #expect(!absent(record: ["com.x:X": .hidden, "com.apple.controlcenter:Clock": .hidden]))
        #expect(!absent(record: ["com.x:X": .hidden, "\(MenuBarItemTag.Namespace.menuBarAgent):Hosted": .hidden]))
        #expect(!absent(record: ["com.x:X": .hidden, "com.own:Icon": .hidden], own: ["com.own"]))
        #expect(!absent(record: ["com.x:X": .hidden, "\(UUID().uuidString):U": .hidden]))
        #expect(!absent(record: ["com.x:X": .hidden, "noseparator": .hidden]))
    }

    @Test("(d) A member the published cache holds means no claim")
    func publishedMember() {
        #expect(!absent(published: ["com.x:X"]))
        #expect(!absent(.alwaysHidden, published: ["com.y:Y"]))
    }

    @Test("(e) A member whose app is in the latest read, or no read at all, means no claim")
    func latestRead() {
        #expect(!absent(running: Self.read(["com.z", "com.x"])))
        #expect(!absent(running: nil))
        #expect(absent(running: Self.read(["com.z", "com.other"])))
    }

    // MARK: Unseen members (#69)

    @Test("Unseen: the section has recorded members and none is published, whatever their apps and kinds")
    func unseenClaimed() {
        #expect(unseen(.hidden))
        #expect(unseen(.alwaysHidden))
        #expect(unseen(.hidden, published: []), "before the first publication nothing of them has been seen either")
        #expect(unseen(.hidden, record: ["\(MenuBarItemTag.Namespace.menuBarAgent):Hosted": .hidden]), "a host's key counts")
    }

    @Test("Unseen: no recorded members, or one published, means no claim; Always Hidden's count in Hidden while it is off")
    func unseenConditions() {
        #expect(!unseen(.visible))
        #expect(!unseen(.hidden, record: [:]))
        #expect(!unseen(.hidden, record: ["com.x:X": .hidden, "com.w:W": .hidden], published: ["com.w:W"]), "one member published")
        #expect(!unseen(.alwaysHidden, published: ["com.y:Y"]))
        #expect(!unseen(.hidden, alwaysHidden: false, published: ["com.y:Y"]), "Y counts in Hidden and is published")
        #expect(unseen(.hidden, record: ["com.y:Y": .alwaysHidden], alwaysHidden: false))
        #expect(!unseen(.alwaysHidden, alwaysHidden: false), "no member is Always Hidden's")
    }

    @Test("A folder never claims, and neither does the Visible section or a controller that isn't Rebrab's")
    func neverForAFolder() {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        let inert = InertSectionController()
        #expect(!ThawBarItems.membersAbsent(in: .hidden, folderMembers: [], itemManager: manager, controller: inert, allowsAlwaysHidden: true))
        #expect(!ThawBarItems.membersAbsent(in: .hidden, folderMembers: nil, itemManager: manager, controller: inert, allowsAlwaysHidden: true))
        #expect(!ThawBarItems.membersAbsent(in: .visible, folderMembers: nil, itemManager: manager, controller: inert, allowsAlwaysHidden: true))
        #expect(!ThawBarItems.membersUnseen(in: .hidden, folderMembers: [], itemManager: manager, controller: inert, allowsAlwaysHidden: true))
        #expect(!ThawBarItems.membersUnseen(in: .hidden, folderMembers: nil, itemManager: manager, controller: inert, allowsAlwaysHidden: true))
        #expect(!ThawBarItems.membersUnseen(in: .visible, folderMembers: nil, itemManager: manager, controller: inert, allowsAlwaysHidden: true))
    }
}
