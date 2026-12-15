//
//  MoveResultMessage.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

/// The short message shown after a move chosen from an item's menu, which
/// says what happened, including when the item did not move.
nonisolated struct MoveResultMessage: Equatable {
    let symbol: String
    let text: String
    /// What the notice adds when a move failed or couldn't be confirmed.
    var detail: String?

    var isFailure: Bool {
        symbol != "checkmark"
    }

    /// A failure stays up long enough to read; a success clears at the usual pace.
    var displayDuration: Duration {
        isFailure ? .seconds(3) : .milliseconds(1200)
    }

    /// A failure also goes to the Layout notice, which lasts longer and VoiceOver announces.
    var refusal: LayoutBarFeedbackCenter.Refusal? {
        guard isFailure, let detail else { return nil }
        return LayoutBarFeedbackCenter.Refusal(title: text, message: detail)
    }

    static var unconfirmed: MoveResultMessage {
        MoveResultMessage(
            symbol: "exclamationmark.triangle",
            text: String(localized: "Couldn’t confirm the move"),
            detail: String(localized: "Check the item’s section in Settings \(Constants.menuArrow) Layout.")
        )
    }

    /// - Parameters:
    ///   - itemName: nil for an item a lock screens as the message posts: it then names no item (MB-SEC-056).
    ///   - committed: Whether the section change was made at all.
    ///   - landed: Whether the item is in the target section afterwards.
    static func make(itemName: String?, sectionTitle: String, committed: Bool, landed: Bool) -> MoveResultMessage {
        let name = itemName ?? String(
            localized: "a locked item",
            comment: "Stands in for the name of an item a locked section hides, in a sentence that would otherwise name it, such as “Moved a locked item to Hidden”."
        )
        switch (committed, landed) {
        case (true, true):
            return MoveResultMessage(symbol: "checkmark", text: String(localized: "Moved \(name) to \(sectionTitle)"))
        case (true, false):
            let text = itemName.map { String(localized: "\($0) didn’t stay in \(sectionTitle)") } ?? String(
                localized: "A locked item didn’t stay in \(sectionTitle)",
                comment: "A move's result when an item didn't stay in the target section and a lock hides its name. The argument is the section's name."
            )
            return MoveResultMessage(
                symbol: "exclamationmark.triangle",
                text: text,
                detail: String(localized: "Try again, or move it in Settings \(Constants.menuArrow) Layout.")
            )
        case (false, _):
            return MoveResultMessage(
                symbol: "exclamationmark.triangle",
                text: String(localized: "Couldn’t move \(name)"),
                detail: String(localized: "The move didn’t go through. Try again, or move it in Settings \(Constants.menuArrow) Layout.")
            )
        }
    }
}
