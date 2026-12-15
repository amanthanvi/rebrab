//
//  SettingsLinkEndpoint+Send.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension SettingsLinkEndpoint {
    /// Sends a message if it fits the limit for its name and says what became of it. Nothing is written for a message that
    /// is over, or when this end has stopped sending; either is logged, by name and size only.
    @discardableResult
    func sendResult(_ message: SettingsLinkMessage) -> SendResult {
        let key = SettingsLinkBudget.key(of: message)
        guard isOpen, !isSendingClosed, !didOverflow else {
            SettingsLinkBudget.log(.closed, key: key, byteCount: message.payloadByteCount ?? 0)
            return .closed
        }
        guard let line = SettingsLinkBudget.fittingLine(of: message, bound: maximumLineBytes) else { return .tooLarge }
        guard writeLine(line) else {
            SettingsLinkBudget.log(.closed, key: key, byteCount: line.count - 1)
            return .closed
        }
        return .sent
    }
}
