//
//  ShelfURLSetup.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchShelf

extension ShelfModel {
    /// Adds a file the test wrote into the Shelf folder, as a received promise.
    @discardableResult
    func addReceivedPromise(_ file: URL, contentHash: String? = nil) -> Bool {
        guard let path = storage.storedPath(of: file), let entry = storage.ownedEntry(at: path) else { return false }
        return addReceivedPromise(entry, contentHash: contentHash)
    }
}

extension ShelfStorage {
    static func contentHash(of url: URL) -> String? {
        (try? FileHandle(forReadingFrom: url)).flatMap(contentHash(reading:))
    }
}
