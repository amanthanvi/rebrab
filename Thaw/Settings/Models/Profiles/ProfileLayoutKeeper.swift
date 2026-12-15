//
//  ProfileLayoutKeeper.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Saves layout changes into the active profile when it keeps them, so the
/// next switch to it brings them back instead of the layout it was saved with.
///
/// A save the bar can't be read for (no Accessibility, or no steady read: ProfileCaptureError) isn't lost: it waits
/// for the next steady read (barReadSteadily) and saves then, unless another profile became the target meanwhile.
@MainActor
final class ProfileLayoutKeeper {
    /// Long enough for a drag's section to be read and its moves to land.
    static let settleDelay: Duration = .seconds(3)

    private static let diagLog = DiagLog(category: "ProfileLayoutKeeper")

    private let delay: Duration
    /// The active profile when it keeps changes and no profile is being
    /// applied, otherwise nil.
    private let target: @MainActor () -> UUID?
    private let save: @MainActor (UUID) throws -> Void
    private let sleep: @MainActor (Duration) async throws -> Void
    private var pending: Task<Void, Never>?
    /// The profile whose save waits for a steady read of the bar, if one does.
    private(set) var awaitingReadableBar: UUID?

    init(
        delay: Duration = ProfileLayoutKeeper.settleDelay,
        target: @escaping @MainActor () -> UUID?,
        save: @escaping @MainActor (UUID) throws -> Void,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.delay = delay
        self.target = target
        self.save = save
        self.sleep = sleep
    }

    /// The keeper for the app's profiles and live layout.
    convenience init(
        profileManager: ProfileManager,
        itemManager: MenuBarItemManager,
        groupManager: MenuBarItemGroupManager,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.init(
            target: { [weak profileManager, weak itemManager] in
                // Never while the saved layout is held: the profile would get the record made from the saved order (#474).
                // Without the app's state the hold can't be read, so nothing is kept.
                guard let profileManager, profileManager.layoutTask == nil,
                      let menuBarManager = itemManager?.appState?.menuBarManager, menuBarManager.layoutHold == nil,
                      let id = profileManager.activeProfileID,
                      profileManager.profiles.first(where: { $0.id == id })?.keepsLayoutChanges == true
                else { return nil }
                return id
            },
            save: { [weak profileManager, weak itemManager, weak groupManager] id in
                guard let profileManager, let itemManager else { return }
                try profileManager.updateProfileLayout(
                    id: id,
                    itemManager: itemManager,
                    groups: groupManager?.readableSnapshot,
                    preservesItemShortcuts: true
                )
            },
            sleep: sleep
        )
        // After the pass that read the bar has ended, not inside it.
        itemManager.cacheCycleState.onSteadyRead = { [weak self] in
            Task { @MainActor [weak self] in self?.barReadSteadily() }
        }
    }

    /// Saves once the bar has settled after the user's last layout change.
    /// A switch to another profile in the meantime drops the save.
    func noteUserLayoutChange() {
        guard let id = target() else { return }
        pending?.cancel()
        awaitingReadableBar = nil
        pending = Task { [weak self, delay, sleep] in
            try? await sleep(delay)
            guard let self, !Task.isCancelled, target() == id else { return }
            pending = nil
            attemptSave(id)
        }
    }

    /// Called after each steady read of the bar: saves the change a bar that couldn't be read held back, if its
    /// profile is still the one that keeps changes. A save still refused waits for the next steady read.
    func barReadSteadily() {
        guard pending == nil, let id = awaitingReadableBar else { return }
        awaitingReadableBar = nil
        guard target() == id else {
            Self.diagLog.info("dropped a held layout save for profile \(id.uuidString): another profile is active")
            return
        }
        attemptSave(id)
    }

    private func attemptSave(_ id: UUID) {
        do {
            try save(id)
            Self.diagLog.info("saved layout changes into profile \(id.uuidString)")
        } catch let error as ProfileCaptureError {
            awaitingReadableBar = id
            Self.diagLog.info("held layout changes for profile \(id.uuidString) until the bar can be read: \(String(describing: error))")
        } catch {
            Self.diagLog.error("couldn't save layout changes into profile \(id.uuidString): \(error.localizedDescription)")
        }
    }
}
