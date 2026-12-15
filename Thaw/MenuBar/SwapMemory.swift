//
//  SwapMemory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What a swap traded, so swapping back can trade it back (MB-SEC-046; rounds 4 and 5 on #62).
///
/// A swap commits the traded sections and writes only the arriving group's order (the items coming from Hidden): the
/// departing group's table values are never written, and Hidden conceals them wherever they sit. So swapping back is a
/// trade of sections alone: the departing items come back at their old places, and the arriving ones go back to Hidden
/// at the places the swap gave them. The memory holds each item's section before the swap and where the swap put it,
/// the sections' order before it, and whether each departing item was drawn, to confirm the swap back by sight. It lives
/// in Defaults' store, is saved before each commit with its phase, and goes when a reset, a profile or a layout restore
/// commits its own layout.
nonisolated struct SwapMemory: Codable, Equatable {
    static let defaultsKey = "RebrabSwapMemory"
    /// A memory of another version, or none while a swap is on, offers no swap back (an upgrade).
    static let currentVersion = 6

    var version = Self.currentVersion
    /// Each item's section before the swap, and where the swap put it.
    var sectionsBefore: [String: String]
    var sectionsSwapped: [String: String]
    /// Each section's order before the swap, left to right.
    var orderBefore: [String: [String]]
    /// Items the user moved while swapped, by ⌘-drag or in Layout, as canonical identifiers: they keep their place.
    var movedByUser: Set<String> = []
    /// Apps (the part of an identifier before its colon) with an unnamed item the user ⌘-dragged while swapped. Which of
    /// its items moved can't be told (ADR 0014: an Item-N key can name another item after a renumbering), so swapping back
    /// leaves every item of the app where it is, and says so. Each with the app's name, for the message.
    var unnamedApps: [String: String] = [:]
    /// A ⌘-drag while swapped whose grabbed item couldn't be read, even from where it was grabbed: swapping back keeps
    /// each arriving item whose drawn order changed since the landing (landedOrder), or, with no order read before the
    /// grab, every arriving item.
    var unknownGrab = false
    /// Where a toggle had got to, saved before each commit, so a relaunch can tell what the sections are (reconcile).
    enum Phase: String, Codable, Sendable {
        /// The swapped sections are being committed, then the arriving order written.
        case swapping
        /// Swapped: the arriving order was written, or as much of it as the writer could.
        case swapped
        /// The sections are being traded back (tradedBack).
        case swappingBack
    }

    var phase = Phase.swapping
    /// Each departing item (Visible before the swap) that was drawn then, with where: inline or in macOS's overflow.
    /// Swapping back is confirmed once each is drawn there again; one that was inline must be inline again.
    var placesBefore: [String: SwapPlace] = [:]
    /// Departing items the item cache didn't hold before the swap (an app that wasn't running): their place can't be
    /// confirmed, and swapping back says so.
    var unconfirmable: Set<String> = []
    /// Visible's items as the bar drew them once the landing ended, left to right; nil before then, and when a grab that
    /// couldn't be read came first, since the read then can't tell what the drag moved.
    var landedOrder: [String]?
    /// The items the swap back commits to another section, each with that section: saved with phase swappingBack, so
    /// a relaunch reads the commit by what it changed. An item it left where it was (the user's) isn't in it.
    var tradedBack: [String: String] = [:]
    /// The whole layout the swap back commits, membership and order, saved with phase swappingBack, so a relaunch can
    /// tell that commit landed (wringer 01#3). Nil in a memory saved before these were kept, which still decodes.
    var tradedBackMap: [String: String]?
    var tradedBackOrder: [String: [String]]?

    /// What the saved bytes hold. Corrupt and newer-version bytes are told apart from none, so they are kept rather
    /// than cleared or overwritten (wringer 01#3). An older version's memory is an upgrade's: it offers no swap back.
    enum LoadState: Equatable {
        case absent
        case loaded(SwapMemory)
        case olderVersion(Int)
        case newerVersion(Int)
        case corrupt

        /// The memory a swap back goes by; nil without one (none, or an older version's).
        var memory: SwapMemory? {
            if case let .loaded(memory) = self { return memory }
            return nil
        }

        /// Whether the bytes can't be used and must be kept as they are: corrupt, or saved by a newer version.
        var isUnusable: Bool {
            switch self {
            case .corrupt, .newerVersion: true
            case .absent, .loaded, .olderVersion: false
            }
        }
    }

    private struct VersionProbe: Decodable {
        var version: Int
    }

    static func loadState(from defaults: UserDefaults = Defaults.store) -> LoadState {
        guard let stored = defaults.object(forKey: defaultsKey) else { return .absent }
        guard let data = stored as? Data, let version = try? JSONDecoder().decode(VersionProbe.self, from: data).version
        else { return .corrupt }
        if version > currentVersion { return .newerVersion(version) }
        if version < currentVersion { return .olderVersion(version) }
        guard let memory = try? JSONDecoder().decode(SwapMemory.self, from: data) else { return .corrupt }
        return .loaded(memory)
    }

    /// The memory, for a reader that only needs one to go by; nil for none, corrupt, older or newer bytes alike.
    static func load(from defaults: UserDefaults = Defaults.store) -> SwapMemory? {
        loadState(from: defaults).memory
    }

    func save(to defaults: UserDefaults = Defaults.store) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// Changes the saved memory as it is now, read again first, so a change saved meanwhile isn't lost. Nothing without one.
    static func update(in defaults: UserDefaults = Defaults.store, _ change: (inout SwapMemory) -> Void) {
        guard var memory = load(from: defaults) else { return }
        change(&memory)
        memory.save(to: defaults)
    }

    static func clear(in defaults: UserDefaults = Defaults.store) {
        defaults.removeObject(forKey: defaultsKey)
    }
}
