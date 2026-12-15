//
//  AdapterStreamGate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization

/// Moves one launch's events to the main actor, in the order they arrive.
final class MainActorHop: Sendable {
    private let supervisor: @MainActor @Sendable () -> AdapterSupervisor?
    private let submissions = Mutex(())
    let launch: Int

    init(supervisor: AdapterSupervisor, launch: Int) {
        self.supervisor = { [weak supervisor] in supervisor }
        self.launch = launch
    }

    func callAsFunction(_ work: @escaping @MainActor @Sendable (AdapterSupervisor) -> Void) {
        submit { work }
    }

    /// Register the timestamp and submit the work together, against expiry and other input.
    func submit(
        _ makeWork: () -> @MainActor @Sendable (AdapterSupervisor) -> Void,
        after: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        submissions.withLock { _ in
            let work = makeWork()
            DispatchQueue.main.async { [self] in
                supervisor()?.ifCurrent(launch, work)
                after()
            }
        }
    }
}

/// Serializes app stream launches until the previous child has been reaped, across module instances.
@MainActor
final class AdapterStreamGate {
    private typealias Begin = @MainActor (@escaping @MainActor @Sendable () -> Void) -> Void
    private var active: UUID?
    private var waiting: [(id: UUID, begin: Begin)] = []

    var pendingAcquisitions: Int { waiting.count }

    func acquire(_ begin: @escaping @MainActor (@escaping @MainActor @Sendable () -> Void) -> Void) -> AdapterCancel? {
        let id = UUID()
        if active == nil {
            start(id, begin)
            return nil
        }
        waiting.append((id, begin))
        return { [weak self] in self?.waiting.removeAll { $0.id == id } }
    }

    private func start(_ id: UUID, _ begin: Begin) {
        active = id
        begin { [self] in
            guard active == id else { return }
            active = nil
            if !waiting.isEmpty {
                let next = waiting.removeFirst()
                start(next.id, next.begin)
            }
        }
    }
}
