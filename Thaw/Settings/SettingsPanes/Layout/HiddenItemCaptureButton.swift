//
//  HiddenItemCaptureButton.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI
import ThawUI

/// A line of text with Capture Hidden Items at its end, under the Layout page's bars and Simple Mode's preview.
struct HiddenItemCaptureFooter<Trailing: View>: View {
    let text: Text
    /// Where Settings search lands for the button, on the page that has one.
    var searchAnchor: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ThawSpacing.base) {
            text
                .font(ThawType.footnote)
                .foregroundStyle(ThawInk.supporting)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: ThawSpacing.base)
            if let searchAnchor {
                HiddenItemCaptureButton()
                    .settingsSearchAnchor(searchAnchor)
            } else {
                HiddenItemCaptureButton()
            }
            trailing
        }
    }
}

extension HiddenItemCaptureFooter where Trailing == EmptyView {
    init(text: Text) {
        self.init(text: text, searchAnchor: nil) { EmptyView() }
    }
}

/// Takes new pictures of the Hidden and Always Hidden items, and says how it went.
struct HiddenItemCaptureButton: View {
    @Environment(AppState.self) private var appState
    @Environment(\.revealLockPresentationID) private var presentationID

    @State private var isCapturing = false
    @State private var result: String?
    /// The capture result shows, so a screening change works it out again.
    @State private var last: HiddenItemCaptureResult?
    @State private var isOptionDown = false
    @State private var flagsMonitor: Any?

    var body: some View {
        Button(Self.title(retakingAll: isOptionDown), systemImage: "camera.viewfinder") {
            capture()
        }
        .buttonStyle(.settingsGlass)
        .disabled(isCapturing)
        .help("Takes pictures of your Hidden and Always Hidden items that have none or a poor one. Hold Option to retake every picture. They may appear in the menu bar for a moment, and with the Native hiding method other icons can move.")
        .onAppear(perform: watchOption)
        .onDisappear(perform: stopWatchingOption)
        // A result shown before a relock may name what it now covers, so it's worked out again (02#1).
        .onChange(of: appState.menuBarManager.revealGate.screeningRevision) {
            guard result != nil, let last else { return }
            let gate = appState.menuBarManager.revealGate
            result = Self.message(for: last, lockedNow: RevealCapturePrewarm.hasLockedSection(gate, for: presentationID), isScreened: { gate.isScreened($0, for: presentationID) })
        }
        .popover(isPresented: isShowingResult) {
            Text(result ?? "")
                .font(ThawType.detail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 280, alignment: .leading)
                .padding(ThawSpacing.base)
        }
    }

    private var isShowingResult: Binding<Bool> {
        Binding(get: { result != nil }, set: { if !$0 { result = nil } })
    }

    private func capture() {
        isCapturing = true
        result = nil
        let retakingAll = Self.retakesAll(modifierFlags: NSEvent.modifierFlags)
        let gate = appState.menuBarManager.revealGate
        // The host and its opening as pressed: its own Unlock may show what it opens, while that opening lasts (#499).
        let host = RevealGate.CaptureHost.pressing(presentationID, in: gate)
        Task {
            let outcome = await appState.imageCache.captureHiddenItems(retakingAll: retakingAll, host: host)
            isCapturing = false
            // A host that closed, or closed and opened again, while this ran says nothing, shown or spoken.
            guard gate.isPressing(host) else { return }
            // Asked again now, for this host: a lock can come on while the capture runs (02#1).
            let message = Self.message(
                for: outcome,
                lockedNow: RevealCapturePrewarm.hasLockedSection(gate, for: presentationID),
                isScreened: { gate.isScreened($0, for: presentationID) }
            )
            last = outcome
            result = message
            AccessibilityAnnouncements.post(message)
        }
    }

    /// Option-click retakes every picture; a plain click leaves good ones alone.
    static func retakesAll(modifierFlags: NSEvent.ModifierFlags) -> Bool {
        modifierFlags.contains(.option)
    }

    /// The title says what a click does now, as a menu item's Option alternate does.
    static func title(retakingAll: Bool) -> String {
        retakingAll ? String(localized: "Retake All Pictures") : String(localized: "Capture Hidden Items")
    }

    private func watchOption() {
        isOptionDown = Self.retakesAll(modifierFlags: NSEvent.modifierFlags)
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            isOptionDown = Self.retakesAll(modifierFlags: event.modifierFlags)
            return event
        }
    }

    private func stopWatchingOption() {
        flagsMonitor.map(NSEvent.removeMonitor)
        flagsMonitor = nil
    }

    /// lockedNow is whether a hidden section is behind the lock for this host as the message is made, and isScreened
    /// whether this host's lists leave an item out now. A name shows only while none of its items is screened, and the
    /// counts only while none they counted is; a lock says to unlock first, and names nothing behind it (02#1, #499).
    /// The default screens everything, so a caller that forgets it names nothing.
    static func message(for result: HiddenItemCaptureResult?, lockedNow: Bool = false, isScreened: (String) -> Bool = { _ in true }) -> String {
        guard let result else {
            return String(localized: "\(Constants.displayName) needs Screen Recording permission to capture items.")
        }
        guard !result.barIsFull else {
            return String(localized: "The menu bar is full on this display, so \(Constants.displayName) can't show your hidden items to take their pictures. Move some Visible items to Hidden, then try again.")
        }
        let unlock = String(
            localized: "Unlock your locked sections first to capture their items.",
            comment: "Capture Hidden Items' message while Hidden or Always Hidden is behind the reveal lock"
        )
        // One line that names no item and gives no count, for what this host's Unlock couldn't reach.
        let leftOut = result.hasLeftOutItems ? [String(localized: "Some items couldn't be captured yet.")] : []
        guard !result.counted.contains(where: isScreened) else { return ([unlock] + leftOut).joined(separator: " ") }
        let notes = (result.hasLockedSections || lockedNow ? [unlock] : []) + leftOut
        guard result.total > 0 || notes.isEmpty else { return notes.joined(separator: " ") }
        let kept = result.kept > 0 ? [String(localized: "Left \(result.kept) good pictures as they were. Option-click to retake them too.")] : []
        let after = (kept + notes).map { " " + $0 }.joined()
        let names = result.missing.filter { !$0.ids.isEmpty && !$0.ids.contains(where: isScreened) }.map(\.name)
        guard !names.isEmpty else {
            return String(localized: "Captured \(result.captured) of \(result.total) items.") + after
        }
        return String(localized: "Captured \(result.captured) of \(result.total) items. No new picture for: \(names.formatted(.list(type: .and))).") + after
    }
}
