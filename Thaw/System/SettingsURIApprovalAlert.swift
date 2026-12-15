//
//  SettingsURIApprovalAlert.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The dialog that asks whether an app may control Rebrab's settings.
///
/// Approving is the dangerous answer, so the dialog makes it the hard one: Deny is the default
/// button (Return) and Escape also denies, Allow needs a click, and Allow stays disabled for a
/// moment after the dialog appears so a keystroke already in flight, meant for another app, can't land on it.
@MainActor
enum SettingsURIApprovalAlert {
    /// How long Allow stays disabled after the dialog appears, as macOS's own security prompts do.
    static let allowDelay: TimeInterval = 1

    /// What the buttons return, in the order they are added: Deny first, so it is the default.
    static let denyResponse = NSApplication.ModalResponse.alertFirstButtonReturn
    static let allowResponse = NSApplication.ModalResponse.alertSecondButtonReturn

    /// The Escape key, which has no named constant.
    private static let escapeKeyCode: UInt16 = 53

    /// Whether a response from the dialog is an approval. Anything but a click on Allow is a denial.
    static func isApproval(_ response: NSApplication.ModalResponse) -> Bool {
        response == allowResponse
    }

    /// What the dialog is about, as the sender described itself. Every text field goes through `SenderText` on its way in.
    struct Display: Equatable {
        var name: String
        var identifier: String
        /// Where its code is on disk.
        var path: String?
        var teamIdentifier: String?
        var isPlatformBinary = false
        var isCommandLineTool = false
        /// The Shortcuts app or its tool: any shortcut that is run can send through it.
        var runsShortcuts = false
        /// The identifier is already approved but this is not the program that was approved.
        var changedProgram = false
        /// The menu bar route asked about, nil for the settings dialog (#159).
        var deputy: SettingsURIDeputyRoute?
        /// Who asks: a sender the dialog describes, or App Intents, which have no caller to describe (SET-021).
        var reader: Reader = .sender
    }

    /// Who a dialog asks for.
    enum Reader: Equatable {
        /// A program that sent a URL, shown by its name, identifier and signature.
        case sender
        /// A shortcut, through Rebrab's App Intents: no program is shown, since none is known (`IntentDeputy`).
        case intents
    }

    /// What a bounded dialog came to (`runBounded`).
    enum Outcome: Equatable {
        case allow
        case deny
        /// Nobody answered within the bound.
        case timedOut
        /// Closed because what it asked about ended while it was up: the grants cleared (the Mac locked or slept).
        case withdrawn
    }

    /// The codes a bounded dialog stops with when nobody clicked.
    static let timedOutResponse = NSApplication.ModalResponse(rawValue: 9_001)
    static let withdrawnResponse = NSApplication.ModalResponse(rawValue: 9_002)

    /// How often a dialog checks its bound, whether it should close, and a stop that waited for it to be current.
    static let boundTick: TimeInterval = 0.5

    /// The width of the sender's text; longer is cut in the middle.
    private static let accessoryWidth: CGFloat = 400

    /// The dialog, with Deny as the default button and Allow disabled until enableAllow.
    ///
    /// **Nothing the sender wrote is in the title or the text.** Its name, identifier and path sit in an accessory view of
    /// single-line labels that cut long text in the middle, so none can wrap onto a line that looks like a trusted one
    /// ("Signed by:"), and each is cleaned by `SenderText` first. The title and the text are fixed, trusted wording.
    static func make(_ display: Display) -> NSAlert {
        if display.reader == .intents {
            return makeForIntents()
        }
        let alert = NSAlert()
        var text: String
        if let deputy = display.deputy {
            (alert.messageText, text) = deputyWording(deputy)
        } else {
            alert.messageText = String(localized: "Allow a program to control \(Constants.displayName) settings?")
            text = String(
                localized: """
                If granted, this app will be able to:

                • Read current settings and configurations
                • Turn features and options on or off
                • Adjust timing values (delays, intervals, timers)
                • Change how \(Constants.displayName) Bar behaves
                • Customize settings for each display

                This permission stays active until removed in \(Constants.displayName)’s Privacy settings.
                """
            )
        }
        if display.changedProgram {
            text += "\n\n" + String(localized: "This is not the program you approved: it is using the identifier of one you did. Check where it is before you allow it.")
        }
        if let team = display.teamIdentifier {
            text += "\n\n" + String(localized: "Signed by: \(SenderText.identifier(team, limit: 20))")
        } else if display.isPlatformBinary {
            text += "\n\n" + String(localized: "This is a program that comes with macOS.")
        } else {
            text += "\n\n" + String(localized: "Warning: This app is not signed by a developer.")
        }
        if display.runsShortcuts {
            text += "\n" + (display.deputy == nil
                ? String(localized: "Any shortcut you run can use this to control \(Constants.displayName).")
                : String(localized: "Any shortcut you run can use this to do the same."))
        }
        if display.isCommandLineTool {
            text += "\n" + (display.deputy == nil
                ? String(localized: "Any program you run can use this tool to control \(Constants.displayName).")
                : String(localized: "Any program you run can use this tool to do the same."))
        }
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.accessoryView = accessoryView(for: display)

        addButtons(to: alert)
        return alert
    }

    /// Deny, the default (Return), then Allow, with no key equivalent and disabled until enableAllow.
    private static func addButtons(to alert: NSAlert) {
        let deny = alert.addButton(withTitle: String(localized: "Deny"))
        let allow = alert.addButton(withTitle: String(localized: "Allow"))
        deny.keyEquivalent = "\r"
        allow.keyEquivalent = ""
        allow.isEnabled = false
        alert.window.initialFirstResponder = deny
    }

    /// The App Intents' dialog (SET-021): fixed wording only. It shows no program, identifier, path or signature line, since
    /// an intent can't learn its caller, and says who can read the items once it's allowed.
    private static func makeForIntents() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = deputyWording(.listItems).title
        alert.informativeText = String(localized: "A shortcut asked to read your menu bar items. Their names can show what an item displays, such as a meeting or a count.")
            + "\n\n"
            + String(localized: "Until \(Constants.displayName) quits or your Mac locks or sleeps, any shortcut that runs can read them, including one that another program on this Mac starts with the shortcuts command. If you didn’t just run such a shortcut, click Deny.")
        alert.alertStyle = .warning
        addButtons(to: alert)
        return alert
    }

    /// The title and text of the dialog for a menu bar route (#159): what the program could do, and how long a yes lasts.
    /// Fixed wording; nothing the sender wrote is in it.
    static func deputyWording(_ route: SettingsURIDeputyRoute) -> (title: String, text: String) {
        let title: String
        var text: String
        switch route.access {
        case .press:
            title = String(localized: "Allow a program to press items in your menu bar?")
            text = String(localized: "It can press any app’s item in your menu bar. A press opens the item’s menu, or does what clicking the item does, which for some items turns something on or off. It can’t choose a command in a menu or type.")
        case .read:
            title = String(localized: "Allow a program to read your menu bar items?")
            text = String(localized: "It can read the names and text of every app’s item in your menu bar, such as a calendar’s next event or a count of unread messages.")
        }
        if route == .dumpItems {
            text += " " + String(localized: "\(Constants.displayName) saves what it reads in a file in ~/Library/Logs/Rebrab, where any program you run can read it.")
        }
        text += "\n\n" + (route.keepsGrant
            ? String(localized: "This lasts until \(Constants.displayName) quits or your Mac locks or sleeps.")
            : String(localized: "This allows it this time only."))
        return (title, text)
    }

    /// The sender's own text, one single-line label per field. Each label shows the cut text and carries the whole of the
    /// cleaned value in its tooltip.
    static func accessoryView(for display: Display) -> NSView {
        var rows: [(String, String, String)] = [
            (String(localized: "Program"), SenderText.display(display.name), SenderText.full(display.name)),
            (String(localized: "Identifier"), SenderText.identifier(display.identifier), SenderText.identifier(display.identifier, limit: 400)),
        ]
        if let path = display.path, display.teamIdentifier == nil || display.changedProgram {
            rows.append((String(localized: "Path"), SenderText.displayPath(path), SenderText.fullPath(path)))
        }
        let keys = rows.map { label($0.0, tooltip: nil, isValue: false) }
        let values = rows.map { label($0.1, tooltip: $0.2, isValue: true) }
        let grid = NSGridView(views: zip(keys, values).map { [$0, $1] })
        grid.rowSpacing = 4
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        // The key column is as wide as its longest label in this language; the values get the rest.
        let keyWidth = keys.map { $0.fittingSize.width }.max() ?? 0
        grid.column(at: 1).width = max(120, accessoryWidth - keyWidth - grid.columnSpacing)
        grid.setFrameSize(NSSize(width: accessoryWidth, height: grid.fittingSize.height))
        return grid
    }

    /// One label that never wraps: a long value is cut in the middle, and the whole of it is in the tooltip.
    private static func label(_ text: String, tooltip: String?, isValue: Bool) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = isValue ? .systemFont(ofSize: 12) : .systemFont(ofSize: 12, weight: .semibold)
        field.textColor = isValue ? .labelColor : .secondaryLabelColor
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingMiddle
        field.cell?.truncatesLastVisibleLine = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.toolTip = tooltip
        return field
    }

    /// Enables the Allow button of a dialog made by make.
    static func enableAllow(in alert: NSAlert) {
        alert.buttons.last?.isEnabled = true
    }

    /// Whether a dialog is on screen now.
    private(set) static var isShowing = false
    /// Whether the last dialog was closed because Rebrab was quitting, not by the person.
    static var endedByQuit = false

    /// Closes the dialog that is up, if any, as a decline: a quit must not wait for someone to answer a question about a
    /// program that is asking (#128). The modal session ends, and the quit goes on.
    static func cancelForQuit() {
        guard isShowing else { return }
        endedByQuit = true
        // Another window's modal session on top keeps its own; the dialog closes as soon as it is current (§2.3).
        stopOwned(denyResponse)
    }

    /// Shows the dialog and returns whether the user clicked Allow.
    static func run(_ display: Display) -> Bool {
        isApproval(runModal(make(display)))
    }

    /// Shows the dialog for at most timeout seconds, and closes it early once shouldClose answers true (SET-021). A quit
    /// closes it as `run`'s does: `.deny`, with `endedByQuit` set. The timer only takes an idle dialog down; the bound is
    /// also checked when a button comes back, so an Allow or a Deny clicked after it, before a late timer fired, is
    /// `.timedOut`.
    /// now and modal stand in for the clock and the modal session in tests.
    static func runBounded(
        _ display: Display,
        timeout: TimeInterval = 60,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        modal: @MainActor (NSAlert) -> NSApplication.ModalResponse = { SettingsURIApprovalAlert.runModal($0) },
        shouldClose: @escaping @MainActor () -> Bool
    ) -> Outcome {
        let start = now()
        let bound = Duration.seconds(timeout)
        let watch = Timer(timeInterval: boundTick, repeats: true) { _ in
            MainActor.assumeIsolated {
                if shouldClose() {
                    stopOwned(withdrawnResponse)
                } else if start.duration(to: now()) >= bound {
                    stopOwned(timedOutResponse)
                }
            }
        }
        RunLoop.current.add(watch, forMode: .common)
        defer { watch.invalidate() }
        let response = modal(make(display))
        return boundedOutcome(of: response, elapsed: start.duration(to: now()), bound: bound)
    }

    /// The outcome of a bounded dialog's response once its time is known: an Allow or a Deny that came back at or after
    /// the bound was given outside it, so it is `.timedOut`, unanswered, and a late Deny starts no cooldown.
    static func boundedOutcome(of response: NSApplication.ModalResponse, elapsed: Duration, bound: Duration) -> Outcome {
        let answered = outcome(of: response)
        return elapsed >= bound && (answered == .allow || answered == .deny) ? .timedOut : answered
    }

    /// The outcome a bounded dialog's response stands for; anything but Allow, the bound or a withdrawal is a Deny.
    static func outcome(of response: NSApplication.ModalResponse) -> Outcome {
        switch response {
        case allowResponse: .allow
        case timedOutResponse: .timedOut
        case withdrawnResponse: .withdrawn
        default: .deny
        }
    }

    /// Runs alert modally, with Allow enabled after allowDelay and Escape as Deny.
    static func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        endedByQuit = false
        isShowing = true
        let previous = owned
        owned = OwnedModal(alert.window)
        // Common modes include the modal panel mode the dialog runs in.
        let timer = Timer(timeInterval: allowDelay, repeats: false) { [weak alert] _ in
            MainActor.assumeIsolated {
                if let alert { enableAllow(in: alert) }
            }
        }
        RunLoop.current.add(timer, forMode: .common)
        // A stop asked for while another modal window was on top is delivered once this dialog is current again.
        let delivery = Timer(timeInterval: boundTick, repeats: true) { _ in
            MainActor.assumeIsolated { deliverPendingStop() }
        }
        RunLoop.current.add(delivery, forMode: .common)
        let escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            escape(event)
        }
        defer {
            isShowing = false
            owned = previous
            timer.invalidate()
            delivery.invalidate()
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        }
        #if DEBUG
            // A test's dialog never shows on the person's screen (SettingsURIApprovalAlert+OffScreen).
            let keeper = isKeptOffScreen ? keepOffScreen(alert.window) : nil
            defer { keeper?.invalidate() }
        #endif
        return alert.runModal()
    }

    /// Escape denies only while this dialog is the modal window; another window on top gets its own Escape.
    static func escape(_ event: NSEvent, modalWindow: () -> NSWindow? = { NSApp.modalWindow }) -> NSEvent? {
        guard event.keyCode == escapeKeyCode, let owned, modalWindow() === owned.window else { return event }
        stopOwned(denyResponse, modalWindow: modalWindow)
        return nil
    }
}
