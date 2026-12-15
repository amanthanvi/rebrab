//
//  ArrivalTriage+Live.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension ArrivalTriage.Environment {
    /// The live app's: the Layout and General settings, the running list, the item cache, the user's moves, the reveal
    /// lock, Rebrab's controller and MB-SEC-041's placement.
    static func live(appState: AppState) -> Self {
        Self(
            mode: { [weak appState] in appState?.settings.layout.newAppArrival ?? .marker },
            lifetime: { ArrivalTriage.lifetime(arguments: .standard) },
            running: { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) },
            isListed: { [weak appState] identifier in
                let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
                return appState?.itemManager.managedItems.contains { $0.canonicalIdentifier == canonical } ?? false
            },
            movedByUser: { UserMoveLog.moved($0, since: $1) },
            showsIcon: { [weak appState] in appState?.settings.general.showThawIcon ?? false },
            alwaysHiddenEnabled: { [weak appState] in appState?.settings.layout.isAlwaysHiddenSectionEnabled ?? false },
            assign: { [weak appState] identifiers, section in
                guard let appState else { return String(localized: "Rebrab’s menu bar control isn’t running") }
                return await ArrivalTriage.assignLive(identifiers, to: section, appState: appState)
            },
            place: { [weak appState] identifier, section, context in
                guard let appState, let controller = appState.menuBarManager.sectionController as? RebrabSectionController else { return nil }
                // A reveal lock that came back since the assignment: nothing reaches the bar.
                guard appState.menuBarManager.revealGate.allowsMove([identifier], to: section) else {
                    return .refused(String(localized: "its section is locked"))
                }
                let placement = ArrivalTriage.answerEnvironment(
                    .live(appState: appState, controller: controller),
                    identifier: identifier,
                    section: section,
                    context: context,
                    others: { [weak controller] in NewIconArrivals.others(than: identifier, in: controller?.sectionItemOrder[$0] ?? []) },
                    drawnVisible: { [weak controller] in
                        guard let controller else { return [] }
                        return controller.drawnOrder().filter {
                            controller.section(for: $0) == .visible && ArrivalInbox.app(of: MenuBarItemTag.canonicalPersistentIdentifier($0)) != nil
                        }
                    },
                    allowsMove: { [weak appState] in appState?.menuBarManager.revealGate.allowsMove([identifier], to: section) ?? false }
                )
                let arrival = NewIconArrivals.Placement(identifier: identifier, section: section, isNewApp: true)
                return await ArrivalPlacement.enqueue(arrival, in: placement).value
            },
            defaults: Defaults.store,
            didChange: { [weak appState] in appState?.menuBarManager.controlItem(withName: .visible)?.applyAppearanceNow() },
            hidePrompt: { [weak appState] in appState?.menuBarManager.newIconFollower.prompt.hide() },
            watchQuits: { ArrivalTriage.watchRunningApps($0) },
            layoutHeld: { [weak appState] in appState?.menuBarManager.layoutHold != nil }
        )
    }
}

extension ArrivalTriage {
    /// How long a question waits: a day, or in a Debug build what -RebrabArrivalLapseSeconds says, for live checks.
    nonisolated static func lifetime(arguments: UserDefaults) -> TimeInterval {
        #if DEBUG
            let seconds = arguments.double(forKey: "RebrabArrivalLapseSeconds")
            if seconds > 0 { return seconds }
        #endif
        return ArrivalInbox.lifetime
    }

    /// Whether Always Hidden is offered as an answer.
    static func answers(alwaysHiddenEnabled: Bool) -> [ArrivalInbox.Answer] {
        ArrivalInbox.Answer.allCases.filter { $0 != .alwaysHide || alwaysHiddenEnabled }
    }

    /// Calls back each time the running list changes, while the observer it returns is kept. The running list, not
    /// NSWorkspace's terminate notification, which macOS doesn't post for a menu bar app (LSUIElement).
    static func watchRunningApps(_ handler: @escaping @MainActor () -> Void) -> AnyObject {
        let observer = RunningApplicationsObserver(onChange: handler)
        observer.start()
        return observer
    }

    /// The answer's assignment, as any user move makes it, on the live app's gate and controller (assign(_:to:gate:)).
    static func assignLive(_ identifiers: [String], to section: MenuBarSectionName, appState: AppState) async -> String? {
        let manager = appState.menuBarManager
        // A question kept from before, answered while the saved layout is held (#474): it waits again, with that reason.
        if let hold = manager.layoutHold { return HeldLayoutText.moveRefused(newer: hold.newerVersion) }
        return await assign(
            identifiers,
            to: section,
            gate: manager.revealGate,
            assignSection: { [weak manager] in manager?.assignSection(section, identifier: $0) },
            authoredSection: { [weak manager] in manager?.sectionController.authoredSection(for: $0) }
        )
    }

    /// A move out of a locked section asks first (as Move All does), and is refused with nothing assigned if it isn't
    /// authorized. Then one explicit edit, scoped to the app's icons, under that move's capability, which unlocks nothing
    /// else (MB-SEC-056); and the record is read back: nil once it holds them in section, else why not.
    static func assign(
        _ identifiers: [String],
        to section: MenuBarSectionName,
        gate: RevealGate,
        assignSection: @MainActor (String) -> Void,
        authoredSection: @MainActor (String) -> MenuBarSectionName?
    ) async -> String? {
        let canonical = identifiers.map(MenuBarItemTag.canonicalPersistentIdentifier)
        let locked = gate.lockedSources(ofMoving: canonical)
        let targets = Dictionary(canonical.map { ($0, section) }) { first, _ in first }
        let assigned: Void? = await gate.withMoveAuthorization(moving: targets) {
            ExplicitLayoutEdit.perform {
                EditScope.carrying(Set(canonical)) {
                    canonical.forEach(assignSection)
                }
            }
        }
        guard assigned != nil else {
            let name = locked.first?.localizedName ?? section.localizedName
            return String(localized: "\(name) is locked, and it wasn’t unlocked", comment: "Why a new app's icons weren't moved")
        }
        guard canonical.allSatisfy({ authoredSection($0) == section }) else {
            return String(localized: "a reveal lock kept it out of \(section.localizedName)", comment: "Why a new app's icons weren't moved")
        }
        return nil
    }

    /// MB-SEC-041's placement environment, made the answer's (MB-SEC-042):
    /// - its index and anchor are answerPlacement's: the marker the user set in the section, else the section's end;
    /// - the user's moves count from the answer at the latest, not from when the placement got its turn, and a move since
    ///   the question was asked stops it (a blocker, checked before the commit and before the write);
    /// - a reveal lock on the icon's section stops it the same way, so a refused commit never reaches the bar;
    /// - a refusal names the section, and names the marker only when the marker was used.
    static func answerEnvironment(
        _ base: ArrivalPlacement.Environment,
        identifier: String,
        section: MenuBarSectionName,
        context: AnswerContext,
        others: @escaping @MainActor (MenuBarSectionName) -> [String],
        drawnVisible: @escaping @MainActor () -> [String],
        allowsMove: @escaping @MainActor () -> Bool,
        movedSince: @escaping @MainActor (String, Date) -> Bool = { UserMoveLog.moved($0, since: $1) }
    ) -> ArrivalPlacement.Environment {
        var placement = base
        let marker = base.markerIndex, beside = base.markerBeside
        let target: @MainActor (MenuBarSectionName, [String]) -> (index: Int?, beside: ArrivalPlacement.Beside?) = { section, others in
            answerPlacement(
                section: section,
                markerIndex: marker(section, others),
                markerBeside: beside(section),
                drawnVisible: drawnVisible(),
                identifier: identifier,
                count: others.count
            )
        }
        placement.markerIndex = { target($0, $1).index }
        placement.markerBeside = { target($0, others($0)).beside }
        let answeredAt = context.answeredAt
        let userOrdered = base.userOrdered, writeVisible = base.writeVisible, blocker = base.blocker
        placement.userOrdered = { userOrdered(min($0, answeredAt)) }
        placement.writeVisible = { canonical, beside, started in await writeVisible(canonical, beside, min(started, answeredAt)) }
        placement.blocker = {
            if let reason = blocker() { return reason }
            if !allowsMove() { return String(localized: "its section is locked") }
            return movedSince(identifier, context.askedAt) ? String(localized: "you moved it yourself") : nil
        }
        let post = base.post, name = base.name
        placement.post = { refusal in
            guard marker(section, others(section)) == nil else { return post(refusal) }
            var retitled = LayoutBarFeedbackCenter.Refusal(
                title: String(localized: "Couldn’t place “\(name(identifier))” in \(section.localizedName)", comment: "Title when a new app's icon couldn't be placed"),
                message: refusal.message
            )
            retitled.announcesUrgently = refusal.announcesUrgently
            retitled.screenTarget = refusal.screenTarget
            post(retitled)
        }
        return placement
    }
}
