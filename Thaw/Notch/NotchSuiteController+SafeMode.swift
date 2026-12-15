//
//  NotchSuiteController+SafeMode.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore

extension NotchSuiteController {
    /// The user's retry of a part safe mode kept off.
    func retry(_ part: String) {
        safeMode.retry(part)
        failedModules.remove(ModuleID(rawValue: part))
        apply()
    }

    /// The notice Settings shows while shows are held.
    var holdNotice: String? {
        guard isHoldingShows, isRunning else { return nil }
        return String(localized: "\(Constants.displayName) quit unexpectedly while the notch was starting. It shows nothing until the modules that were starting have started again.")
    }

    var firstShowModules: Set<ModuleID> {
        Set(firstShowModulesByOrderIn.values.joined())
    }

    /// Marks running modules drawn by each panel while the shell's first show is in progress.
    /// The window ends when all those order-ins finish or the marker wait expires.
    func markFirstShow(orderIn: UUID, drawing modules: [ModuleID]) {
        guard !hasShownPanel else { return }
        if firstShowClear == nil {
            safeMode.markStarting(SafeModeLedger.firstShow)
            let wait = markerWait
            firstShowClear = Task { [weak self] in
                await wait()
                guard !Task.isCancelled else { return }
                self?.clearFirstShow()
            }
        }
        let drawn = Set(modulesDrawn(by: modules).filter { running[$0] != nil })
        let newlyDrawn = drawn.subtracting(firstShowModules)
        firstShowModulesByOrderIn[orderIn, default: []].formUnion(drawn)
        for id in newlyDrawn {
            safeMode.markStarting(id.rawValue)
        }
    }

    func finishFirstShow(orderIn: UUID) {
        guard let finished = firstShowModulesByOrderIn.removeValue(forKey: orderIn) else { return }
        clearFinishedShowModules(finished.subtracting(firstShowModules))
        if firstShowModulesByOrderIn.isEmpty { clearFirstShow() }
    }

    private func clearFirstShow() {
        guard firstShowClear != nil else { return }
        hasShownPanel = true
        firstShowClear?.cancel()
        firstShowClear = nil
        safeMode.clear(SafeModeLedger.firstShow)
        clearFinishedShowModules(firstShowModules)
        firstShowModulesByOrderIn = [:]
    }

    private func clearFinishedShowModules(_ modules: Set<ModuleID>) {
        // A module still in its first 30 s keeps its start marker.
        for id in modules where !startMarked.contains(id) {
            safeMode.clear(id.rawValue)
        }
    }
}
