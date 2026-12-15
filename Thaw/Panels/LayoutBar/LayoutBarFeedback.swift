//
//  LayoutBarFeedback.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel

/// Publishes transient, user-facing explanations for layout actions the app
/// refused to perform.
///
/// Deliberately not an NSAlert. A modal sheet in response to a direct
/// manipulation gesture is disproportionate, and it covers the very layout bar
/// the user needs to look at. The drop still snaps back, and the pane shows a
/// dismissible warning pill alongside it, matching how the pane already
/// surfaces "hiding unavailable".
@MainActor
@Observable
final class LayoutBarFeedbackCenter {
    /// What a refusal names, an item, an app or a group's members, so its announcement and ``LayoutRefusalNotice`` screen
    /// it while it's behind a lock, however long the notice stays up (wringer 01#8, 2.7; MB-SEC-056).
    nonisolated struct ScreenTarget: Equatable, Sendable {
        var itemIdentifiers: [String] = []
        var ownerIdentifiers: [String] = []
        /// When true, if none of ``ownerIdentifiers`` matches a known owner in the layout record (for example,
        /// an exited non-/Applications app keyed only by executable name), screen whenever any section lock is active.
        var failClosedWhenOwnerUnresolved = false
        var screenedTitle: String
        /// The message in its place, for a refusal whose message names what's screened too.
        var screenedMessage: String?
    }

    nonisolated struct Refusal: Identifiable, Equatable, Sendable {
        let id = UUID()
        var title: String
        var message: String
        /// Refusals that come from macOS keeping its own items in place, which the pane explains in one line.
        var isAboutSystemItems = false
        /// Whether VoiceOver announces it at high priority: a refusal of the user's own action. Something Rebrab did on its
        /// own, such as placing a new item, is announced at normal priority.
        var announcesUrgently = true
        /// What it names, on every refusal that names an item, an app or a group (`naming`); nil for one that names nothing.
        var screenTarget: ScreenTarget?
        /// A refusal that names nothing, whatever its caller names: `naming` leaves it be, so no relock retitles it.
        var namesNothing = false

        static func == (lhs: Refusal, rhs: Refusal) -> Bool {
            lhs.id == rhs.id
        }

        /// The same refusal with its target's screened title, and message if it has one, in place of its own.
        nonisolated func screened(by target: ScreenTarget) -> Refusal {
            var copy = self
            copy.title = target.screenedTitle
            copy.message = target.screenedMessage ?? message
            return copy
        }
    }

    private var rawRefusal: Refusal?

    /// The current refusal, screened dynamically when ``screenRefusal`` is attached.
    var refusal: Refusal? {
        rawRefusal.map { screenRefusal?($0) ?? $0 }
    }

    /// The current refusal screened against ``gate`` right now, for views that observe ``RevealGate`` directly.
    func displayedRefusal(using gate: RevealGate) -> Refusal? {
        rawRefusal.map(gate.screenedRefusal)
    }

    /// Screens a refusal that names something at announcement and read time (attached by ``UnnamedItemRefusalRelay``).
    @ObservationIgnored var screenRefusal: (@MainActor (Refusal) -> Refusal)?

    /// VoiceOver announcement sink. Tests may override it to inspect announced strings.
    @ObservationIgnored var announce: @MainActor (_ text: String, _ urgent: Bool) -> Void = { text, urgent in
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: (urgent ? NSAccessibilityPriorityLevel.high : .medium).rawValue,
            ]
        )
    }

    /// How long a refusal stays on screen before clearing itself. Long enough to
    /// read a sentence, short enough that a stale message never explains an
    /// action the user has since forgotten about.
    private static let lifetime: Duration = .seconds(8)

    private var clearTask: Task<Void, Never>?

    func post(_ refusal: Refusal) {
        rawRefusal = refusal
        let announced = screenRefusal?(refusal) ?? refusal
        // VoiceOver users never see the pill appear, so announce it. Mirrors
        // LayoutResetControls, which announces its inline status the same way.
        announce("\(announced.title). \(announced.message)", announced.announcesUrgently)
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            guard !Task.isCancelled else { return }
            self?.rawRefusal = nil
        }
    }

    func clear() {
        clearTask?.cancel()
        clearTask = nil
        rawRefusal = nil
    }

    // MARK: Unnamed items that changed (#309)

    /// An app whose unnamed items changed since the user placed them (UntitledKeyDrift), named as it runs.
    struct UntitledDrift: Identifiable, Equatable {
        let bundleID: String
        let name: String
        var id: String {
            bundleID
        }
    }

    /// The apps Layout's UntitledDriftNotice names. Set by the section controller's pass, until its keys are forgotten or
    /// worn again; it lasts while the drift does, so it isn't a refusal that clears itself.
    private(set) var untitledDrift: [UntitledDrift] = []

    func noteUntitledDrift(_ bundleIDs: Set<String>) {
        untitledDrift = bundleIDs.sorted().map { bundleID in
            UntitledDrift(bundleID: bundleID, name: NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName ?? bundleID)
        }
    }

    // MARK: Message builders

    /// A whole-group move that could not be applied to every member.
    ///
    /// Names the blocking app, and states the consequence plainly, "no items
    /// were moved", because the visible result is a snap-back that otherwise
    /// reads as the app ignoring the drag. The reveal lock's refusal names no group: an unnamed group is named after its
    /// members, and a member behind the lock is what it keeps out of sight, so this one sink covers every caller.
    static nonisolated func blockedGroupMove(
        groupName: String,
        section: MenuBarSection.Name,
        refusal: GroupMoveRefusal
    ) -> Refusal {
        // A saved layout this build can't read refuses every move, so its line names no group (#474).
        guard refusal != .layoutUnreadable else {
            var held = HeldLayoutText.layoutRefusal
            held.namesNothing = true
            return held
        }
        guard refusal != .lockedSection else {
            var locked = Refusal(
                title: String(
                    localized: "Couldn’t move group to \(section.localizedName)",
                    comment: "Title shown when a group move was refused by the reveal lock; it names no group or item"
                ),
                message: String(
                    localized: "\(refusal.localizedReason) Groups always move together, so no items were moved.",
                    comment: "Explanation shown when a whole-group move was refused"
                )
            )
            locked.namesNothing = true
            return locked
        }
        var blocked = Refusal(
            title: String(
                localized: "“\(groupName)” couldn’t move to \(section.localizedName)",
                comment: "Title shown when a whole-group move was refused"
            ),
            message: String(
                localized: "\(refusal.localizedReason) Groups always move together, so no items were moved.",
                comment: "Explanation shown when a whole-group move was refused"
            )
        )
        // Its reason can name a member, so naming(group:) shows this in its place once a member is behind a lock.
        blocked.screenTarget = ScreenTarget(screenedTitle: screenedGroupTitle, screenedMessage: String(
            localized: "Groups always move together, so no items were moved.",
            comment: "Explanation shown in place of a refused group move's, which could name an item behind the reveal lock"
        ))
        return blocked
    }

    /// A drag of one of Apple's own items, refused only because the switch that
    /// governs them is off.
    ///
    /// The switch sits below the editor where a user watching an item snap
    /// back will not find it, so the message names it and says where it is.
    /// The search panel posts this too, so the location is the full Settings
    /// path rather than "below".
    static nonisolated func systemItemHidingDisabled(
        itemName: String,
        section: MenuBarSection.Name
    ) -> Refusal {
        Refusal(
            title: String(
                localized: "“\(itemName)” couldn’t move to \(section.localizedName)",
                comment: "Title shown when an Apple item was refused because system item hiding is off"
            ),
            message: String(
                localized: "It’s one of Apple’s own items, which macOS keeps in the menu bar unless \(Constants.displayName) asks it not to. Choose Standard under Hiding method in Settings \(Constants.menuArrow) Layout to move it.",
                comment: "Explanation shown when an Apple item was refused because system item hiding is off"
            ),
            isAboutSystemItems: true
        )
    }

    /// Explains a refused move of a spacer, including one in a larger selection.
    static nonisolated func spacerRefusal(for items: [MenuBarItem], to section: MenuBarSection.Name) -> Refusal? {
        guard section != .visible, items.contains(where: { MenuBarSpacerIdentity.matches($0.tag) }) else { return nil }
        return spacerVisibleOnly(in: section)
    }

    static nonisolated func spacerVisibleOnly(in section: MenuBarSection.Name) -> Refusal {
        Refusal(
            title: String(localized: "Couldn’t move to \(section.localizedName)"),
            message: MenuBarSpacerIdentity.visibleOnlyReason
        )
    }

    /// A drag refused for a reason the user cannot change.
    ///
    /// Distinguished from systemItemHidingDisabled(itemName:section:) on
    /// purpose: pointing someone at a switch that would not have helped is
    /// worse than saying plainly that the item stays put.
    static nonisolated func itemCannotMove(
        itemName: String,
        section: MenuBarSection.Name
    ) -> Refusal {
        Refusal(
            title: String(
                localized: "“\(itemName)” couldn’t move to \(section.localizedName)",
                comment: "Title shown when an item cannot be assigned to a section"
            ),
            message: String(
                localized: "macOS doesn’t allow this item to leave its place in the menu bar.",
                comment: "Explanation shown when an item cannot be assigned to a section"
            ),
            isAboutSystemItems: true
        )
    }

    /// Layout's out-of-room "Move to Hidden" left an item where it is: hiding works per app, and moving it would also hide
    /// the app's other items, or nothing while one of them is in Visible (#180).
    static nonisolated func hidesWithItsApp(itemName: String, appName: String) -> Refusal {
        Refusal(
            title: String(
                localized: "“\(itemName)” wasn’t moved to Hidden",
                comment: "Title shown when the out-of-room warning's Move to Hidden skips an item whose app has other items"
            ),
            message: String(
                localized: "\(appName) has other items on the bar, and hiding works per app. Move it in Layout.",
                comment: "Explanation shown when the out-of-room warning's Move to Hidden skips an item whose app has other items"
            )
        )
    }

    /// hidesWithItsApp(itemName:appName:)'s message while the item or its app is behind a lock: it names neither.
    static nonisolated var hidesWithItsAppScreened: String {
        String(
            localized: "Its app has other items on the bar, and hiding works per app. Move it in Layout.",
            comment: "Explanation shown when the out-of-room warning's Move to Hidden skips an item, behind the reveal lock, whose app has other items"
        )
    }

    /// A drag started on an item macOS does not let anything move.
    static nonisolated func itemNotMovable(itemName: String) -> Refusal {
        Refusal(
            title: String(
                localized: "“\(itemName)” can’t be moved",
                comment: "Title shown when a drag starts on an item macOS does not allow to move"
            ),
            message: String(
                localized: "macOS doesn’t allow this item to leave its place in the menu bar.",
                comment: "Explanation shown when an item cannot be assigned to a section"
            ),
            isAboutSystemItems: true
        )
    }

    /// A drag started on an item whose app is not responding.
    static nonisolated func ownerUnresponsive(itemName: String) -> Refusal {
        Refusal(
            title: String(
                localized: "“\(itemName)” can’t be moved",
                comment: "Title shown when a drag starts on an item macOS does not allow to move"
            ),
            message: String(
                localized: "Its app isn’t responding. Restart the app to move this item. Other items may not move reliably until then.",
                comment: "Explanation shown when a drag starts on an item whose app is hung"
            )
        )
    }

    /// A section change asked for from Thaw while arrangement mode is Manual.
    ///
    /// In Manual the bar decides membership: an item's section is the side of
    /// the dividers it sits on. Assigning it from here would leave it on the
    /// wrong side, hidden with one section and revealed in another.
    static nonisolated func manualSectionChange() -> Refusal {
        Refusal(
            title: String(
                localized: "Move it in the menu bar",
                comment: "Title shown when a section change is refused because arrangement mode is Manual"
            ),
            message: String(
                localized: "Item arrangement is set to Manual, so an item's section is the side of the dividers it sits on. ⌘-drag it past a divider in the menu bar, or switch to Automatic in Settings \(Constants.menuArrow) Layout.",
                comment: "Explanation shown when a section change is refused because arrangement mode is Manual"
            )
        )
    }

    /// A group reorder whose physical AX moves did not settle.
    ///
    /// The model is canonical either way; what the user sees is a cluster that
    /// did not finish regrouping, which is worth saying rather than only logging.
    static nonisolated func groupRegatherIncomplete(groupName: String, section: MenuBarSection.Name) -> Refusal {
        Refusal(
            title: String(
                localized: "“\(groupName)” didn’t finish regrouping",
                comment: "Title shown when a group reorder did not converge"
            ),
            message: String(
                localized: "macOS didn’t apply every move in \(section.localizedName). The group’s saved order is correct and \(Constants.displayName) will try again.",
                comment: "Explanation shown when a group reorder did not converge"
            )
        )
    }
}

/// Shows Layout's explanation for an unnamed item the store couldn't move.
@MainActor
final class UnnamedItemRefusalRelay {
    private let center: NotificationCenter
    private var observer: (any NSObjectProtocol)?

    init(
        feedback: LayoutBarFeedbackCenter,
        center: NotificationCenter = .default,
        revealGate: (@MainActor () -> RevealGate?)? = nil
    ) {
        self.center = center
        if let revealGate {
            feedback.screenRefusal = { refusal in
                revealGate()?.screenedRefusal(refusal) ?? refusal
            }
        }
        observer = center.addObserver(
            forName: MechanismPositionStore.unnamedItemRefused,
            object: nil,
            queue: .main
        ) { [weak feedback] notification in
            guard let refusal = notification.object as? LayoutBarFeedbackCenter.Refusal else { return }
            MainActor.assumeIsolated { feedback?.post(refusal) }
        }
    }

    isolated deinit {
        if let observer { center.removeObserver(observer) }
    }
}
