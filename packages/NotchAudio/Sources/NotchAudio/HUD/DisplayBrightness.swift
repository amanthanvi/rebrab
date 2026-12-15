//
//  DisplayBrightness.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// The display brightness interface: S10's one private interface (ADR 0016 §5; S10 plan §10).
/// Two declared C prototypes, loaded with `dlopen` and `dlsym`; no selector. Both symbols are
/// required, or brightness is unavailable.
struct DisplayBrightness: Sendable {
    var get: @Sendable (CGDirectDisplayID) -> Float?
    var set: @Sendable (CGDirectDisplayID, Float) -> Bool

    private typealias GetFunction = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFunction = @convention(c) (CGDirectDisplayID, Float) -> Int32

    static let frameworkPath = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"

    /// Loads both symbols, or nil. Called only when brightness is switched on and verified, so
    /// nothing private enters the process otherwise. One load serves the whole process, across
    /// controller restarts (council r3 #12).
    static func load() -> DisplayBrightness? {
        shared
    }

    private static let shared: DisplayBrightness? = loadOnce()

    /// The one `dlopen`. A handle whose symbols don't both resolve is closed again.
    private static func loadOnce() -> DisplayBrightness? {
        guard let handle = dlopen(frameworkPath, RTLD_LAZY | RTLD_LOCAL) else { return nil }
        guard let getSymbol = dlsym(handle, "DisplayServicesGetBrightness"),
              let setSymbol = dlsym(handle, "DisplayServicesSetBrightness")
        else {
            dlclose(handle)
            return nil
        }
        let getBrightness = unsafeBitCast(getSymbol, to: GetFunction.self)
        let setBrightness = unsafeBitCast(setSymbol, to: SetFunction.self)
        return DisplayBrightness(
            get: { display in
                var value: Float = 0
                guard getBrightness(display, &value) == 0, value.isFinite, (0 ... 1).contains(value) else { return nil }
                return value
            },
            set: { display, value in
                setBrightness(display, min(1, max(0, value))) == 0
            }
        )
    }
}
