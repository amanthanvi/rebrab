//
//  SettingsProcessHost+Requests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension SettingsProcessHost {
    /// Runs the page's request and sends back its answer, or the words of the error it threw.
    func answer(
        _ id: UUID,
        _ name: String,
        _ payload: Data,
        from endpoint: SettingsLinkEndpoint,
        generation asked: Int
    ) {
        guard isCurrentRequestEndpoint(endpoint, generation: asked) else { return }
        guard !isTooLarge(payload, forRequest: name, id: id, on: endpoint) else { return }
        // An approval edit runs and answers in this turn, reading back what it wrote without echoing it (#425).
        if let handler = immediateRequests[name] {
            // The handler checks its reply against this link's limit for the reply, the one sendReply applies.
            let replyLimit = SettingsLinkBudget.limit(.reply, name, bound: endpoint.maximumLineBytes)
            let reply = SettingsLinkMessage.$replyLineLimit.withValue(replyLimit) {
                endpoint.reloading { Self.reply(id, result: Result { try handler(payload) }) }
            }
            // Kept for a future await in this lane: today a handler can't suspend between the two checks (R425x).
            guard isCurrentRequestEndpoint(endpoint, generation: asked) else { return }
            sendReply(reply, requestName: name, to: endpoint)
            return
        }
        guard let handler = app.features.lazy.compactMap({ $0.requests[name] }).first else {
            diagLog.warning("The settings process asked for an unknown request")
            sendReply(.reply(id: id, payload: nil, failure: "\(name)"), requestName: name, to: endpoint)
            return
        }
        Task { @MainActor [weak self] in
            // Re-check before invoking the handler: the endpoint may have retired or stopped sending while queued.
            guard let self, isCurrentRequestEndpoint(endpoint, generation: asked) else { return }
            let reply: SettingsLinkMessage
            do {
                reply = try await .reply(id: id, payload: handler(payload), failure: nil)
            } catch {
                reply = .reply(id: id, payload: nil, failure: error.localizedDescription)
            }
            // A settings process that has since retired, stopped sending, started draining, or been replaced gets no reply.
            guard isCurrentRequestEndpoint(endpoint, generation: asked) else { return }
            sendReply(reply, requestName: name, to: endpoint)
        }
    }

    /// Answers a request whose payload is over its name's limit with the link's failure, before any handler runs: the
    /// Privacy and Reveal Lock requests carry only a little, so a larger one is refused here (#428). The test is the cheap
    /// bound, never stricter than the line, so a request the reader accepted at the link's limit is never refused by it.
    private func isTooLarge(_ payload: Data, forRequest name: String, id: UUID, on endpoint: SettingsLinkEndpoint) -> Bool {
        let limit = SettingsLinkBudget.limit(.request, name, bound: endpoint.maximumLineBytes)
        guard SettingsLinkBudget.exceeds(payloadBytes: payload.count, limit: limit) else { return false }
        SettingsLinkBudget.log(.tooLarge, key: SettingsLinkBudget.Key(kind: .request, name: name), byteCount: payload.count)
        let failure = SettingsRequestError.frameTooLarge.localizedDescription
        sendReply(.reply(id: id, payload: nil, failure: failure), requestName: name, to: endpoint)
        return true
    }

    /// Sends a reply that fits the limit for the request it answers, or a short failure under the same ID so the request
    /// ends now (#425). That failure fits any limit a link can have (`SettingsLinkMessage.minimumLineBytes`).
    func sendReply(_ reply: SettingsLinkMessage, requestName: String, to endpoint: SettingsLinkEndpoint) {
        guard case let .reply(id, payload, _) = reply else { return }
        let limit = SettingsLinkBudget.limit(.reply, requestName, bound: endpoint.maximumLineBytes)
        if !SettingsLinkBudget.exceeds(payloadBytes: payload?.count ?? 0, limit: limit),
           let line = try? reply.checkedLine(maximumLineBytes: limit) {
            _ = endpoint.writeLine(line)
        } else {
            SettingsLinkBudget.log(.tooLarge, key: SettingsLinkBudget.Key(kind: .reply, name: requestName), byteCount: payload?.count ?? 0)
            endpoint.send(.reply(id: id, payload: nil, failure: SettingsRequestError.frameTooLarge.localizedDescription))
        }
    }

    static func reply(_ id: UUID, result: Result<Data, any Error>) -> SettingsLinkMessage {
        switch result {
        case let .success(payload): .reply(id: id, payload: payload, failure: nil)
        case let .failure(error): .reply(id: id, payload: nil, failure: error.localizedDescription)
        }
    }
}
