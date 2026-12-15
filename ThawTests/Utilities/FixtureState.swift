//
//  FixtureState.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// A test and its main-actor callbacks share one changing input.
@MainActor
final class FixtureState<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}
