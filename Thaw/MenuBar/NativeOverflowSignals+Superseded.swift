//
//  NativeOverflowSignals+Superseded.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// When the chevron probe's memo is no answer because a newer bar read disagrees with it (#306).
///
/// The memo lives 2 s and the store's cached bar read 1 s, so a look with no cached read could answer from a memo older
/// than a read that had already said otherwise. After a gap the filter reported it at once; at a hold's recheck it cancelled
/// the pending flip. The look (RebrabSectionController.lookAtOverflow) asks probeAnswer only when it has no cached read that
/// answers for the display, so a fresh read decides as it always has.
///
/// The memo counts as no answer when all three hold:
/// - the store's last good read ended at or after the memo's walk started, so a tie, or a read that straddles the walk's
///   start, overrides;
/// - that read covers the display: NativeOverflow.state(of:on:) answers for it, the look's own test;
/// - its activity differs from the memo's. An unavailable memo has none, so it is never overridden.
///
/// Otherwise the memo is used as before. An override leaves the look's observation unknown, so the look returns the
/// filter's report, and it warms (its probe is nil): the warm's look decides from a fresh read and walk. It fires only when
/// the newer read and the memo disagree, so the kept answer is no worse than the memo's. The old read never answers, so its
/// 1 s limit stands.
/// - After a display change an old read can cover a re-arranged display: an unknown and a warm, never a wrong answer.
/// - After a table write (invalidateSnapshot) there is no last read, and the memo is used as before.
/// - There's no check that the read is from the running MenuBarAgent: a read from before a restart has a memo as old or
///   older, and overriding it gives a fresh warm, where the check would hand the answer back to that memo.
/// - A memo newer than the last read is used as before, even one that repeats older evidence under its walk's stamp (the
///   masked sighting, the absence cooldown: #313).
extension NativeOverflowSignals {
    /// The memo's reading for the display at displayBounds, or nil when lastRead overrides it (above).
    static func probeAnswer(_ memo: Memo?, lastRead: StampedRead?, on displayBounds: CGRect) -> NativeOverflowReading? {
        guard let memo else { return nil }
        let remembered = NativeOverflow.state(barRead: nil, sweep: sweep(memo.reading))
        guard remembered != .unknown, let lastRead, lastRead.endedAt >= memo.readAt,
              let read = NativeOverflow.state(of: lastRead.snapshot, on: displayBounds),
              read.isActive != remembered.isActive
        else { return memo.reading }
        return nil
    }
}
