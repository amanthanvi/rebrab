//
//  MoveWrites.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// The record keys a section move actually wrote, collected as the controller commits them (#520): the moved items, the keys
/// each strands, a group's members and the absent siblings a Native move carries along. A move that wants to say where its items
/// went reads this after the commit instead of predicting it before. Nothing is recorded outside a scope that sets `current`.
@MainActor
final class MoveWrites {
    @TaskLocal static var current: MoveWrites?

    /// The canonical record keys written, in the order they were first written.
    private(set) var keys: [String] = []

    func note(_ identifiers: [String]) {
        for identifier in identifiers {
            let key = SectionLayoutRecord.key(identifier)
            if !keys.contains(key) { keys.append(key) }
        }
    }
}
