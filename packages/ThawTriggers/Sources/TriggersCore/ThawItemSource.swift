//
//  ThawItemSource.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// The menu bar items Thaw last reported, asked for with rebrab://list-items.
@MainActor
@Observable
public final class ThawItemSource {
    public private(set) var items: [ThawItem] = []
    public private(set) var problem: String?
    @ObservationIgnored public var request: ((String) -> Void)?
    /// Called after each reply that carried items.
    @ObservationIgnored public var onItems: (() -> Void)?
    @ObservationIgnored private var pendingRequestID: String?

    public init() {}

    /// Forget replies already queued for an earlier connection or Zen state.
    public func invalidateRequest() {
        pendingRequestID = nil
    }

    public func refresh() {
        let requestID = UUID().uuidString
        pendingRequestID = requestID
        request?(requestID)
    }

    /// Only a reply to the request in flight counts. Any app can open the module's URL
    /// scheme, so a reply with no request ID never matches, even before the first request.
    public func receive(_ reply: ThawItemList.Reply) {
        guard let pendingRequestID, reply.requestID == pendingRequestID else { return }
        self.pendingRequestID = nil
        switch reply.items {
        case let .success(items):
            self.items = items
            problem = nil
            onItems?()
        case let .failure(.thaw(_, details)):
            problem = details
        }
    }
}
