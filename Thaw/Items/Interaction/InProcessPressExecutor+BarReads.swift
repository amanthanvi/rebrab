//
//  InProcessPressExecutor+BarReads.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import Foundation
import MenuBarModel
import ThawAXCore

nonisolated extension InProcessPressExecutor {
    private static let diagLog = DiagLog(category: "InProcessPressExecutor")

    enum ExtrasBarReadResult {
        case entries(elements: [AXUIElement], labels: [AXRawElementLabels])
        case unavailable
        case refused(PressRefusalReason)
    }

    enum HostedChildResolution {
        /// `childrenUnread`: the child's own children couldn't be read, so it is pressed alone. The press logs that only
        /// once the child's identity checks out (#438).
        case resolved(count: Int, labels: AXRawElementLabels, candidates: [AXUIElement], childrenUnread: Bool)
        case unavailable
        case refused(PressRefusalReason)
    }

    /// The AX reads the live bar paths make. Children and PIDs are read strictly, so an AX error
    /// is never taken for an empty bar or a child of another process.
    struct BarReader: Sendable {
        var extrasBar: @Sendable (pid_t, Float) -> AXUIElement?
        var hostedBar: @Sendable (Float) -> AXUIElement?
        var children: @Sendable (AXUIElement) -> AXReadResult<[AXUIElement]>
        var pid: @Sendable (AXUIElement) -> AXReadResult<pid_t>

        static let live = BarReader(
            extrasBar: { AXPrimitives.extrasMenuBar(pid: $0, messagingTimeout: $1) },
            hostedBar: { AXPrimitives.menuBarAgentExtrasBar(messagingTimeout: $0) },
            children: { AXPrimitives.childrenResult(of: $0) },
            pid: { AXPrimitives.pidResult(of: $0) }
        )

        /// The element's children, none when it has no children attribute, or nil on an AX error.
        func strictChildren(of element: AXUIElement) -> [AXUIElement]? {
            switch children(element) {
            case let .value(elements): elements
            case .absent: []
            case .error: nil
            }
        }

        /// The children of bar that sourcePID owns, or nil when a child's PID can't be read:
        /// that child could be a second one of sourcePID's.
        func children(of bar: AXUIElement, ownedBy sourcePID: pid_t) -> [AXUIElement]? {
            guard let all = strictChildren(of: bar) else { return nil }
            var owned: [AXUIElement] = []
            for child in all {
                guard case let .value(childPID) = pid(child) else { return nil }
                if childPID == sourcePID { owned.append(child) }
            }
            return owned
        }
    }

    private static func readStrictLabel(
        for element: AXUIElement,
        messagingTimeout: Float,
        context: CommitContext
    ) -> AXRawElementLabels? {
        switch context.extractLabels(element, timeout: messagingTimeout) {
        case let .labels(extracted):
            return extracted
        case .error, .timedOut:
            return nil
        }
    }

    private static func readStrictLabels(
        for elements: [AXUIElement],
        messagingTimeout: Float,
        context: CommitContext
    ) -> [AXRawElementLabels]? {
        var labels: [AXRawElementLabels] = []
        labels.reserveCapacity(elements.count)
        for child in elements {
            guard let extracted = readStrictLabel(for: child, messagingTimeout: messagingTimeout, context: context) else {
                return nil
            }
            labels.append(extracted)
        }
        return labels
    }

    static func readExtrasBarEntries(
        pid: pid_t,
        messagingTimeout: Float,
        context: CommitContext
    ) -> ExtrasBarReadResult {
        #if DEBUG
        if let reader = context.hooks?.extrasBarChildren {
            guard let entries = reader(pid) else { return .unavailable }
            if context.hooks?.labelReader != nil {
                guard let labels = readStrictLabels(
                    for: entries.map(\.element),
                    messagingTimeout: messagingTimeout,
                    context: context
                ) else {
                    return .refused(.identityUnverified)
                }
                return .entries(elements: entries.map(\.element), labels: labels)
            }
            return .entries(elements: entries.map(\.element), labels: entries.map(\.labels))
        }
        #endif
        let reads = context.barReader
        guard let bar = reads.extrasBar(pid, messagingTimeout),
              let children = reads.strictChildren(of: bar)
        else {
            return .unavailable
        }
        guard let labels = readStrictLabels(for: children, messagingTimeout: messagingTimeout, context: context) else {
            return .refused(.identityUnverified)
        }
        return .entries(elements: children, labels: labels)
    }

    static func resolveHostedChild(
        sourcePID: pid_t,
        messagingTimeout: Float,
        context: CommitContext
    ) -> HostedChildResolution {
        #if DEBUG
        if let reader = context.hooks?.hostedBarChildren {
            guard let all = reader() else { return .unavailable }
            let matching = all.filter { $0.pid == sourcePID }
            guard let first = matching.first else { return .unavailable }
            if context.hooks?.labelReader != nil {
                guard let labels = readStrictLabel(
                    for: first.element,
                    messagingTimeout: messagingTimeout,
                    context: context
                ) else {
                    return .refused(.identityUnverified)
                }
                return .resolved(count: matching.count, labels: labels, candidates: first.candidates, childrenUnread: false)
            }
            return .resolved(count: matching.count, labels: first.labels, candidates: first.candidates, childrenUnread: false)
        }
        #endif
        let reads = context.barReader
        guard let bar = reads.hostedBar(messagingTimeout),
              let matching = reads.children(of: bar, ownedBy: sourcePID),
              let child = matching.first
        else {
            return .unavailable
        }
        guard let labels = readStrictLabel(for: child, messagingTimeout: messagingTimeout, context: context) else {
            return .refused(.identityUnverified)
        }
        guard let grandchildren = reads.strictChildren(of: child) else {
            return .resolved(count: matching.count, labels: labels, candidates: [child], childrenUnread: true)
        }
        return .resolved(count: matching.count, labels: labels, candidates: grandchildren + [child], childrenUnread: false)
    }

    /// A hosted child's own children only refine which element takes the press (the child is identified and
    /// labelled, or, for the process-scoped press, owned by the source), so an AX error reading them presses
    /// the child alone instead of failing the press.
    static func logUnreadHostedChildren(_ context: CommitContext) {
        diagLog.debug("press: the hosted child's children couldn't be read; pressing the child")
        #if DEBUG
        context.hooks?.loggedUnreadHostedChildren?()
        #endif
    }

    /// One hosted child's candidates for the process-scoped press: its own children and then the child, or the child
    /// alone when its children can't be read (`childrenUnread`). The press logs that only for a list it reaches (#438).
    struct HostedCandidateList {
        let candidates: [AXUIElement]
        let childrenUnread: Bool
    }

    /// The process-scoped press's candidates: one list per hosted child sourcePID owns, in bar order. Nil when the
    /// bar or its children can't be read, or when a child's PID can't be read: that child could be the source's
    /// first, and the press takes the first list that accepts, so skipping it could press another of the app's
    /// items (#438).
    static func resolveHostedCandidateLists(
        sourcePID: pid_t,
        messagingTimeout: Float,
        context: CommitContext
    ) -> [HostedCandidateList]? {
        #if DEBUG
        if let reader = context.hooks?.hostedBarChildren {
            return reader()?.filter { $0.pid == sourcePID }.map { HostedCandidateList(candidates: $0.candidates, childrenUnread: false) }
        }
        #endif
        let reads = context.barReader
        guard let bar = reads.hostedBar(messagingTimeout),
              let owned = reads.children(of: bar, ownedBy: sourcePID)
        else {
            return nil
        }
        return owned.map { child in
            guard let grandchildren = reads.strictChildren(of: child) else {
                return HostedCandidateList(candidates: [child], childrenUnread: true)
            }
            return HostedCandidateList(candidates: grandchildren + [child], childrenUnread: false)
        }
    }
}
