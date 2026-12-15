//
//  UnavailableChevronProbe.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

// Rebrab's stand-in for the overflow chevron hit-test, until Rebrab has its own (M2 S3).
// docs/MENUBAR_CONTROL_BOUNDARY.md lists the seams, their callers and what this stub turns off.

/// A chevron hit-test that never runs; the Accessibility walk still finds
/// chevrons that MenuBarAgent publishes as elements.
nonisolated struct UnavailableChevronProbe: MenuBarChevronProbing {
    func detectChevrons(in _: CGRect, additionalOwnerBundleIDs _: Set<String>) -> [CGRect] {
        []
    }

    func readOverflowChevrons(in _: CGRect) -> NativeOverflowReading {
        .unavailable
    }
}
