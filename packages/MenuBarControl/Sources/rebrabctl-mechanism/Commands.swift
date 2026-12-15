import AppKit
import ApplicationServices
import Foundation
import MenuBarControl
import MenuBarControlCore

@MainActor
enum Commands {
    // MARK: status

    struct StatusReport: Encodable {
        struct Grant: Encodable {
            var target: String
            var file: String
            var grant: String
            var access: String
        }

        var containerPreferences: String
        var assessmentMode: String
        var accessibilityTrusted: Bool
        var postEventAccess: Bool
        var fullDiskAccess: Bool
        var grants: [Grant]
        var journal: [String: [String]]
        var holder: String
        var stateDirectory: String
    }

    static func status(_ controller: MenuBarController, _ args: Arguments) throws {
        let grants = GrantTarget.allCases.map { target -> StatusReport.Grant in
            let state = controller.grants.activate(target)
            let container = target.container()
            return .init(target: target.rawValue, file: container.plistPath, grant: state.description,
                         access: ContainerPreferences.access(container).rawValue)
        }
        var journalError: String?
        let journal: Journal
        do { journal = try controller.journal.load() } catch {
            journalError = String(describing: error)
            journal = Journal()
        }
        let state = AssessmentState.load()
        let holder = Holder.live().map { record in
            "pid \(record.pid); hidden: \(state.hidden.joined(separator: ",")); explicit allow: \(state.explicitAllow.map { "\($0.count) apps" } ?? "no")"
        } ?? "not running"
        let report = StatusReport(
            containerPreferences: ContainerPreferences.unsupportedReason.map { "unsupported: \($0)" } ?? "supported",
            assessmentMode: AssessmentModeController.unsupportedReason.map { "unsupported: \($0)" } ?? "supported",
            accessibilityTrusted: MenuBarAgentReader.isTrusted,
            postEventAccess: CGPreflightPostEventAccess(),
            fullDiskAccess: GrantStore.hasFullDiskAccess,
            grants: grants,
            journal: ["table": journal.table.touched.keys.sorted(), "tracked": journal.tracked.keys.sorted()],
            holder: holder,
            stateDirectory: controller.stateDirectory.path)
        if args.flag("json") { try printJSON(report); return }
        print("container preferences: \(report.containerPreferences)")
        print("assessment mode:       \(report.assessmentMode)")
        print("accessibility:         \(report.accessibilityTrusted ? "trusted" : "not trusted")")
        print("post events:           \(report.postEventAccess ? "allowed" : "not allowed")")
        print("full disk access:      \(report.fullDiskAccess ? "yes" : "no")")
        for grant in grants { print("grant \(grant.target.padding(toLength: 8, withPad: " ", startingAt: 0)) \(grant.grant); file \(grant.access)") }
        if let journalError { print("journal:               UNREADABLE: \(journalError)") }
        let unconfirmedReveals = Set(journal.perAppRevealUnconfirmed)
        for app in journal.perAppRevealedByPresent {
            // An unconfirmed reveal may not have reached the switch: hide reads it before writing.
            let effect = unconfirmedReveals.contains(app)
                ? "may have been left revealed by an unfinished present (its switch wasn't read back)" : "was left revealed by an unfinished present"
            print("per-app:               \(app) \(effect); run: hide \(app) --per-app")
        }
        print("journal:               \(journal.table.touched.count) table, \(journal.tracked.count) tracked entries\(journal.table.original.map { "; original table snapshot of \($0.count) entries" } ?? "")")
        for key in report.journal["table"]! { print("  table   \(key)") }
        for key in report.journal["tracked"]! { print("  tracked \(key)") }
        print("assessment holder:     \(holder)")
        print("state:                 \(report.stateDirectory)")
    }

    // MARK: list

    struct ListedItem: Encodable {
        var region: String
        var key: String?
        var predictedValue: Double?
        var tableValue: Double?
        var x: Double
        var width: Double
        var pid: Int32
        var kind: String
        var bundleID: String?
        var path: String?
        var executable: String?
        var label: String?
        var ambiguities: [String]
    }

    static func list(_ controller: MenuBarController, _ args: Arguments) throws {
        let (snapshot, table, bar) = try controller.resolvedBar()
        var rows: [ListedItem] = []
        if let bar {
            let ordered = bar.items.sorted { ($0.predictedValue ?? .infinity) > ($1.predictedValue ?? .infinity) }
            for resolved in ordered {
                rows.append(row(resolved.item, region: resolved.region.rawValue, key: resolved.key?.rawValue,
                                predicted: resolved.predictedValue, table: resolved.tableValue,
                                ambiguities: resolved.ambiguities.map(\.description)))
            }
            for other in bar.others { rows.append(row(other, region: other.kind.rawValue, key: nil, predicted: nil, table: nil, ambiguities: [])) }
        } else {
            for item in snapshot.items.sorted(by: { $0.frame.minX < $1.frame.minX }) {
                rows.append(row(item, region: item.kind.rawValue, key: nil, predicted: nil, table: nil, ambiguities: []))
            }
        }
        var absent: [(String, Double)] = []
        if args.flag("all"), let table, let bar {
            let present = bar.presentKeys
            absent = table.leftToRight.filter { !present.contains($0.key) }.map { ($0.key.rawValue, $0.value) }
        }
        if args.flag("json") {
            struct Output: Encodable { var items: [ListedItem]; var absent: [String: Double]?; var tableReadable: Bool }
            try printJSON(Output(items: rows, absent: args.flag("all") ? Dictionary(uniqueKeysWithValues: absent) : nil, tableReadable: table != nil))
            return
        }
        if table == nil { print("(position table not readable: run `grant table` to see keys)") }
        print("REGION     VALUE  TABLE      X     W    PID  KEY / OWNER")
        for r in rows {
            let owner = r.key ?? r.bundleID ?? r.executable ?? r.label ?? r.kind
            var line = "\(r.region.padding(toLength: 9, withPad: " ", startingAt: 0)) \(pad(fmt(r.predictedValue), 6)) \(pad(fmt(r.tableValue), 6)) \(pad(fmt(r.x), 6)) \(pad(fmt(r.width), 5)) \(pad(String(r.pid), 6))  \(owner)"
            if r.key != nil, let bundle = r.bundleID { line += "  [\(bundle)]" }
            if !r.ambiguities.isEmpty { line += "  AMBIGUOUS: " + r.ambiguities.joined(separator: "; ") }
            print(line)
        }
        if args.flag("all") {
            print("-- table entries not drawn (\(absent.count)) --")
            for (key, value) in absent { print("absent    \(pad(fmt(value), 6))  \(key)") }
        }
    }

    static func row(_ item: DrawnItem, region: String, key: String?, predicted: Double?, table: Double?, ambiguities: [String]) -> ListedItem {
        ListedItem(region: region, key: key, predictedValue: predicted, tableValue: table, x: item.frame.minX, width: item.frame.width,
                   pid: item.ownerPID, kind: item.kind.rawValue, bundleID: item.bundleID, path: item.bundlePath,
                   executable: item.executableName, label: item.label, ambiguities: ambiguities)
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    // MARK: grants

    static func target(_ args: Arguments, allowAll: Bool = false) throws -> [GrantTarget] {
        guard args.positionals.count == 1 else { throw CLIError.usage("expected one of: table, tracked\(allowAll ? ", all" : "")") }
        if allowAll, args.positionals[0] == "all" { return GrantTarget.allCases }
        guard let target = GrantTarget(rawValue: args.positionals[0]) else { throw CLIError.usage("unknown grant target \(args.positionals[0])") }
        return [target]
    }

    static func grant(_ controller: MenuBarController, _ args: Arguments) throws {
        let target = try target(args)[0]
        if let reason = ContainerPreferences.unsupportedReason(for: target.container()) { throw CLIError(code: .unsupported, message: reason.description) }
        let url: URL
        do {
            url = try GrantPanel.run(for: target, store: controller.grants)
        } catch GrantError.cancelled {
            throw CLIError(code: .notPermitted, message: "cancelled; nothing granted")
        }
        let state = controller.grants.activate(target)
        let entries = target == .table ? try controller.table.read().raw.count : try controller.allowance.read().pairs.count
        print("granted \(url.path)")
        print("grant: \(state); read \(entries) \(target == .table ? "position entries" : "tracked apps")")
    }

    static func revoke(_ controller: MenuBarController, _ args: Arguments) throws {
        for target in try target(args, allowAll: true) {
            let existed = try controller.grants.revoke(target)
            print("\(target.rawValue): \(existed ? "bookmark deleted" : "no bookmark stored")")
        }
    }

    // MARK: move / drag

    static func placement(_ args: Arguments) throws -> (Placement, String) {
        switch (args.option("before"), args.option("after")) {
        case (let anchor?, nil): return (.before, anchor)
        case (nil, let anchor?): return (.after, anchor)
        default: throw CLIError.usage("give exactly one of --before <key> or --after <key>")
        }
    }

    static func move(_ controller: MenuBarController, _ args: Arguments, drag: Bool) throws {
        guard args.positionals.count == 1 else { throw CLIError.usage("move <key> --before|--after <key>") }
        let (placement, anchorText) = try placement(args)
        if drag { return try commandDrag(controller, args.positionals[0], placement, anchorText) }
        try printMove(controller.move(parseKey(args.positionals[0]), placement, parseKey(anchorText)), parseKey(args.positionals[0]), placement, parseKey(anchorText))
    }

    /// Several moves in one process ("<key> before|after <key>" each), as a long-lived app makes them.
    static func moves(_ controller: MenuBarController, _ args: Arguments) throws {
        guard !args.positionals.isEmpty else { throw CLIError.usage("moves \"<key> before|after <key>\"...") }
        for (index, spec) in args.positionals.enumerated() {
            let parts = spec.split(separator: " ").map(String.init)
            guard parts.count == 3, let placement = Placement(rawValue: parts[1]) else { throw CLIError.usage("bad move \(spec)") }
            print("-- move \(index + 1) in process \(getpid())")
            try printMove(controller.move(parseKey(parts[0]), placement, parseKey(parts[2])), parseKey(parts[0]), placement, parseKey(parts[2]))
        }
    }

    static func printMove(_ report: MenuBarController.MoveReport, _ item: ItemKey, _ placement: Placement, _ anchor: ItemKey) {
        switch report.status {
        case .alreadyInPlace:
            print("\(item) is already \(placement.rawValue) \(anchor); nothing written")
        case .confirmed:
            for change in report.changes { print("wrote \(change)") }
            print("confirmed on the bar: \(item) is drawn \(placement.rawValue) \(anchor), \(ms(report.writeToConfirm)) after the write, by \(report.confirmation) (rounds: \(report.rounds))")
        case .recheckOnReveal:
            for change in report.changes { print("wrote \(change)") }
            print("success, recheck on reveal: \(item) is \(placement.rawValue) \(anchor) by \(report.confirmation) (rounds: \(report.rounds))")
        }
    }

    /// Item reference for ⌘-drag: a table key, or `app:<bundleID>[#n]` (n-th visible item of the app from the left).
    static func locate(_ text: String, in snapshot: MenuBarSnapshot, bar: ResolvedBar?, controller: MenuBarController) throws -> DrawnItem {
        if text.hasPrefix("app:") {
            let spec = text.dropFirst(4).split(separator: "#", maxSplits: 1)
            let bundleID = String(spec[0]), index = spec.count > 1 ? Int(spec[1]) ?? 0 : 0
            let items = snapshot.items.filter { $0.kind == .statusItem && $0.bundleID == bundleID }.sorted { $0.frame.minX < $1.frame.minX }
            guard index < items.count else { throw ControlError.notDrawn(text) }
            return items[index]
        }
        guard let bar else { throw ControlError.grantMissing(.table, .missing) }
        let key = parseKey(text)
        // Same identity rule as move and present: an unambiguous match, or a label learned while values matched.
        guard let signature = controller.signature(of: key, in: bar, snapshot: snapshot),
              let item = snapshot.items.first(where: { $0.isTableItem && $0.signature == signature }) else {
            if let resolved = bar.item(for: key), !resolved.ambiguities.isEmpty { throw ControlError.ambiguous(key, resolved.ambiguities) }
            throw ControlError.notDrawn(key.rawValue)
        }
        return item
    }

    static func commandDrag(_ controller: MenuBarController, _ itemText: String, _ placement: Placement, _ anchorText: String) throws {
        let (snapshot, _, bar) = try controller.resolvedBar()
        let item = try locate(itemText, in: snapshot, bar: bar, controller: controller)
        let anchor = try locate(anchorText, in: snapshot, bar: bar, controller: controller)
        if let cut = snapshot.items.first(where: { $0.kind == .overflowIndicator })?.frame.maxX {
            for (text, drawn) in [(itemText, item), (anchorText, anchor)] where drawn.frame.minX < cut - 0.5 { throw DragError.notVisible(text) }
        }
        if anchor.ownerPID == snapshot.agentPID, placement == .after || anchor.identifier == "com.apple.menuextra.clock" {
            throw PlanError.pinned(ItemKey(anchor.identifier ?? "system item"))
        }
        let start = CGPoint(x: item.frame.midX, y: item.frame.midY)
        let end = CommandDrag.dropPoint(for: placement, anchor: anchor.frame)
        print("⌘-drag \(itemText) from x=\(fmt(start.x)) to x=\(fmt(end.x))")
        try CommandDrag.drag(from: start, to: end)
        let began = Date()
        while Date().timeIntervalSince(began) < 3 {
            if let shot = try? controller.reader.snapshot(), shot.isSettled {
                let visible = shot.items.filter(\.isTableItem).sorted { $0.frame.minX < $1.frame.minX }
                let a = visible.firstIndex { $0.ownerPID == item.ownerPID && abs($0.frame.width - item.frame.width) < 0.5 }
                let b = visible.firstIndex { $0.ownerPID == anchor.ownerPID && abs($0.frame.width - anchor.frame.width) < 0.5 && $0.childIndex != visible[a ?? 0].childIndex }
                if let a, let b, placement == .before ? a + 1 == b : b + 1 == a {
                    print("confirmed on the bar after \(ms(Date().timeIntervalSince(began)))")
                    return
                }
            }
            usleep(50_000)
        }
        throw ControlError.unconfirmed("the drag did not place \(itemText) \(placement.rawValue) \(anchorText)")
    }

    // MARK: hide / show / present

    static func setVisible(_ controller: MenuBarController, _ args: Arguments, visible: Bool) throws {
        guard args.positionals.count == 1 else { throw CLIError.usage("\(visible ? "show" : "hide") <bundleID> [--per-app]") }
        let bundleID = args.positionals[0]
        let running = MenuBarController.isRunning(bundleID)
        let start = Date()
        let state = AssessmentState.load()
        if args.flag("per-app") {
            // Only one hide backend is ever active.
            if state.isNeeded {
                throw CLIError(code: .failure, message: "Standard hiding is active (hidden: \(state.hidden.joined(separator: ", "))\(state.explicitAllow != nil ? "; assess on" : "")); run `assess off` before using --per-app")
            }
            try controller.requireWriteGrant(.tracked)
            let outcome = try controller.allowance.setAllowed(visible, bundleID: bundleID)
            if !outcome.changed { print("\(bundleID) already \(visible ? "allowed" : "hidden") (per-app); nothing written") }
            else { print("Per-app: wrote trackedApplications \(bundleID) isAllowed \(outcome.previous) → \(outcome.allowed) (journaled)") }
        } else {
            if let reason = AssessmentModeController.unsupportedReason { throw CLIError(code: .unsupported, message: reason) }
            let journal = try controller.journal.load()
            if visible, !state.hidden.contains(bundleID) {
                let note = journal.perAppHidden.contains(bundleID) ? " (it is hidden per-app: use show --per-app)" : ""
                print("\(bundleID) is not hidden by Standard hiding\(note)")
                return
            }
            if !visible, !journal.perAppHidden.isEmpty {
                // Switching from Per-app to Standard first replays the trackedApplications journal.
                try controller.requireWriteGrant(.tracked)
                let outcome = try controller.allowance.restore()
                for replay in outcome.replayed { print("Per-app → Standard: restored \(replay.key) isAllowed = \(replay.value.map(describe) ?? "absent")") }
                if !outcome.skipped.isEmpty {
                    throw CLIError(code: .failure, message: "cannot switch to Standard: \(outcome.skipped.map { "\($0.key): \($0.reason)" }.joined(separator: "; "))")
                }
            }
            let applied = try Holder.update { state in
                if visible { state.hidden.removeAll { $0 == bundleID } }
                else if !state.hidden.contains(bundleID) { state.hidden.append(bundleID) }
            }
            print("Standard: \(visible ? "showing" : "hiding") \(bundleID); holder applied in \(ms(Date().timeIntervalSince(start)))\(applied.map { " (\($0.allowCount) apps allowed)" } ?? " (no longer needed; holder released the assertion)")")
        }
        guard running else { print("\(bundleID) is not running; nothing to confirm on the bar"); return }
        let elapsed = controller.waitForApp(bundleID, drawn: visible)
        guard elapsed != nil else { throw ControlError.unconfirmed("\(bundleID) is still \(visible ? "absent from" : "drawn on") the bar") }
        print("confirmed on the bar: \(bundleID) \(visible ? "drawn" : "gone") \(ms(Date().timeIntervalSince(start))) after the command")
    }

    /// The running app a present target names: a bundle ID, or a key whose location is a bundle ID or executable name.
    static func presentTarget(_ text: String) throws -> (bundleID: String, key: ItemKey?) {
        guard text.contains(ItemKey.separator) || text.hasPrefix(ItemKey.statusPrefix) else { return (text, nil) }
        let key = parseKey(text)
        guard let location = key.location else { throw CLIError.usage("present needs a status item key or a bundle ID") }
        let owners = Set(NSWorkspace.shared.runningApplications.filter { app in
            ItemLocation.candidates(bundleID: app.bundleIdentifier, bundlePath: app.bundleURL?.path, executableName: app.executableURL?.lastPathComponent).contains(location)
        }.compactMap(\.bundleIdentifier))
        guard owners.count == 1, let bundleID = owners.first else {
            if owners.isEmpty { throw ControlError.notDrawn("\(key) (no running app has location \(location))") }
            throw ControlError.ambiguous(key, [.sharedLocation(location, pids: [])])
        }
        return (bundleID, key)
    }

    static func present(_ controller: MenuBarController, _ args: Arguments) throws {
        guard args.positionals.count == 1 else { throw CLIError.usage("present <key|bundleID> [--hold seconds]") }
        let (bundleID, key) = try presentTarget(args.positionals[0])
        let hold = Double(args.option("hold") ?? "3") ?? 3
        guard MenuBarController.isRunning(bundleID) else { throw ControlError.notDrawn("\(bundleID) (not running)") }
        let standard = AssessmentState.load().hidden.contains(bundleID)
        let perAppHidden = try controller.journal.load().perAppHidden
        let perApp = !standard && perAppHidden.contains(bundleID)
        let backend = standard ? "Standard (handover to an assertion that also allows the app)" : perApp ? "Per-app (journaled isAllowed → true)" : "not hidden"
        let trigger = Date()
        var signalGuard: PresentSignalGuard?
        defer { signalGuard?.cancel() }
        var rehidden = false
        // Registered before anything is revealed, so every exit path hides the app again.
        func hideAgain() throws {
            guard !rehidden else { return }
            rehidden = true
            let start = Date()
            if standard { try Holder.update { $0.presenting.removeAll { $0.bundleID == bundleID } } }
            if perApp { _ = try controller.allowance.setAllowed(false, bundleID: bundleID) }
            if standard || perApp {
                guard let gone = controller.waitForApp(bundleID, drawn: false) else {
                    throw ControlError.unconfirmed("\(bundleID) is still drawn 4 s after re-hiding")
                }
                print("hidden again: gone \(ms(gone)) after re-hiding (\(ms(Date().timeIntervalSince(start))) including the write)")
            }
        }
        do {
            if standard {
                guard let me = ProcessIdentity.of(getpid()) else { throw CLIError(code: .failure, message: "cannot identify this process") }
                try Holder.update { state in
                    if !state.presenting.contains(where: { $0.bundleID == bundleID }) { state.presenting.append(.init(bundleID: bundleID, owner: me)) }
                }
            } else if perApp {
                try controller.requireWriteGrant(.tracked)
                // A signal must not leave the app revealed: hide it again, then exit. (SIGKILL cannot be caught;
                // the reveal is journaled as temporary, so the app still counts as hidden.)
                signalGuard = PresentSignalGuard {
                    do {
                        _ = try controller.allowance.setAllowed(false, bundleID: bundleID)
                        return nil
                    } catch {
                        // The journal still holds the temporary reveal, so the app keeps counting as hidden.
                        return "could not hide \(bundleID) again: \(error); run: hide \(bundleID) --per-app"
                    }
                }
                _ = try controller.allowance.setAllowed(true, bundleID: bundleID, temporary: true)
            }
            try presentRevealed(controller, bundleID: bundleID, key: key, hold: hold, trigger: trigger, standard: standard, perApp: perApp, backend: backend)
        } catch {
            do { try hideAgain() } catch let rehide { throw CLIError(code: .failure, message: "\(error); and re-hiding failed: \(rehide)") }
            throw error
        }
        try hideAgain()
    }

    /// Re-hides on SIGINT, SIGTERM or SIGHUP while a Per-app `present` has an app revealed, then exits.
    final class PresentSignalGuard {
        private var sources: [any DispatchSourceSignal] = []
        private let signals = [SIGINT, SIGTERM, SIGHUP]

        /// - Parameter rehide: hides the app again; returns nil on success or the error to report.
        init(rehide: @escaping @Sendable () -> String?) {
            for number in signals {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    if let failure = rehide() {
                        stderr("present interrupted by signal \(number): \(failure)")
                        exit(1)
                    }
                    stderr("present interrupted by signal \(number): hid the app again")
                    exit(128 + number)
                }
                source.resume()
                sources.append(source)
            }
        }

        func cancel() {
            sources.forEach { $0.cancel() }
            sources = []
            for number in signals { signal(number, SIG_DFL) }
        }
    }

    static func presentRevealed(_ controller: MenuBarController, bundleID: String, key: ItemKey?, hold: TimeInterval, trigger: Date,
                                standard: Bool, perApp: Bool, backend: String) throws {
        let allowedAt = Date().timeIntervalSince(trigger)
        print("backend: \(backend)")
        guard controller.waitForApp(bundleID, drawn: true, timeout: 3) != nil else {
            throw ControlError.unconfirmed("\(bundleID) did not appear on the bar")
        }
        let visibleAt = Date().timeIntervalSince(trigger)

        // Pick the item to press; an ambiguous match is never pressed.
        let (snapshot, _, bar) = try controller.resolvedBar()
        let drawn = snapshot.items.filter { $0.kind == .statusItem && $0.bundleID == bundleID }
        let item: DrawnItem
        if let key {
            guard let bar, let resolved = bar.item(for: key) else { throw ControlError.notDrawn(key.rawValue) }
            guard resolved.ambiguities.isEmpty else { throw ControlError.ambiguous(key, resolved.ambiguities) }
            item = resolved.item
        } else {
            guard drawn.count == 1 else {
                throw CLIError(code: .failure, message: "\(bundleID) has \(drawn.count) items; name one by key (see list)")
            }
            item = drawn[0]
        }
        let pressStart = Date()
        let result = try controller.agent.press(item)
        if result == .mismatched { throw ControlError.unconfirmed("the element at \(key?.rawValue ?? bundleID)'s place belongs to another item now; not pressed") }
        var openAt: TimeInterval?
        while Date().timeIntervalSince(pressStart) < 1.5 {
            if !MenuPresence.openWindows(ownerPID: item.ownerPID).isEmpty { openAt = Date().timeIntervalSince(trigger); break }
            usleep(5_000)
        }
        print("trigger → allowed:  \(standard || perApp ? ms(allowedAt) : "-")")
        print("trigger → drawn:    \(ms(visibleAt))")
        print("AX press via MenuBarAgent: \(result)")
        print("trigger → menu open (fully revealed): \(openAt.map(ms) ?? "no menu or popover seen")")
        guard openAt != nil else { return }
        let holdStart = Date()
        var closedBy = "timeout"
        while Date().timeIntervalSince(holdStart) < hold {
            if MenuPresence.openWindows(ownerPID: item.ownerPID).isEmpty { closedBy = "the user"; break }
            usleep(20_000)
        }
        if closedBy == "timeout" {
            // Stand-in for the user closing it: AXCancel on the open menu, not a keystroke.
            let cancel = MenuPresence.openMenu(ownerPID: item.ownerPID).map { AXUIElementPerformAction($0, kAXCancelAction as CFString) }
            let closeStart = Date()
            while Date().timeIntervalSince(closeStart) < 1, !MenuPresence.openWindows(ownerPID: item.ownerPID).isEmpty { usleep(10_000) }
            closedBy = "AXCancel after \(fmt(hold)) s (\(cancel.map { $0 == .success ? "ok" : "AXError \($0.rawValue)" } ?? "no AXMenu found"))"
        }
        print("menu closed by: \(closedBy); closed: \(MenuPresence.openWindows(ownerPID: item.ownerPID).isEmpty)")
    }

    // MARK: journal

    /// `journal ack-quarantine`: mark a quarantined (unreadable) journal as reviewed so writes can resume.
    /// `journal discard-order`: drop the order journal without restoring (when AX never confirms a restore);
    /// prints what it discards. The bar keeps its current order; trackedApplications entries are kept.
    static func journal(_ controller: MenuBarController, _ args: Arguments) throws {
        switch args.positionals {
        case ["ack-quarantine"]:
            let files = try controller.journal.acknowledgeQuarantine()
            print(files.isEmpty ? "no quarantined journal" : files.map { "acknowledged \($0.path)" }.joined(separator: "\n"))
        case ["discard-order"]:
            let discarded = try controller.journal.update { journal -> TableJournal in
                let table = journal.table
                journal.clearTable()
                return table
            }
            guard !discarded.isEmpty || discarded.original != nil else { print("no order journal"); return }
            print("discarding the order journal: snapshot of \(discarded.original?.count ?? 0) entries; \(discarded.touched.count) moved entries:")
            for (key, entry) in discarded.touched.sorted(by: { $0.key < $1.key }) {
                let original = entry.writes.first?.previous.map(describe) ?? "absent"
                print("  \(key): before Rebrab \(original), last written \(entry.writes.last?.written.map(describe) ?? "absent")")
            }
            print("discarded; the bar keeps its current order")
        default:
            throw CLIError.usage("journal ack-quarantine | journal discard-order")
        }
    }

    // MARK: dump (diagnostic, read-only)

    /// Prints the raw preference value as an XML plist (trackedApplications decoded to its key/value array).
    static func dump(_ controller: MenuBarController, _ args: Arguments) throws {
        let target = try target(args)[0]
        guard controller.grants.activate(target).isUsableForWrites else { throw ControlError.grantMissing(target, controller.grants.activate(target)) }
        let value: PlistValue
        if target == .table {
            value = try controller.table.read().plist
        } else {
            let tracked = try controller.allowance.read()
            value = .array(tracked.pairs.flatMap { [$0.key, $0.value] })
        }
        FileHandle.standardOutput.write(try value.encoded(format: .xml))
    }

    // MARK: watch (handover spike)

    /// Polls MenuBarAgent's window as fast as it can and reports any sample in which a hidden app is drawn or
    /// the set of Apple items changes: evidence for or against a visible flash during an assertion handover.
    static func watch(_ controller: MenuBarController, _ args: Arguments) throws {
        let duration = Double(args.option("seconds") ?? "3") ?? 3
        let hidden = Set(args.list("hidden") ?? [])
        let reader = MenuBarAgentReader(messagingTimeout: 0.5)
        var samples = 0, flashes: [String] = [], systemChanges: [String] = []
        var lastSystem: [String]?
        var lastHiddenDrawn = false
        var intervals: [Double] = []
        let start = Date()
        var previous = start
        while Date().timeIntervalSince(start) < duration {
            guard let shot = try? reader.snapshot() else { continue }
            let now = Date()
            intervals.append(now.timeIntervalSince(previous))
            previous = now
            samples += 1
            let t = String(format: "%.0f ms", now.timeIntervalSince(start) * 1000)
            let drawnHidden = shot.items.filter { $0.kind == .statusItem && $0.bundleID.map(hidden.contains) == true }
            if !drawnHidden.isEmpty, !lastHiddenDrawn { flashes.append("\(t): hidden app drawn (\(Set(drawnHidden.compactMap(\.bundleID)).sorted().joined(separator: ",")))") }
            if drawnHidden.isEmpty, lastHiddenDrawn { flashes.append("\(t): hidden app gone again") }
            lastHiddenDrawn = !drawnHidden.isEmpty
            let system = shot.items.filter { $0.kind == .systemItem || $0.kind == .liveActivity }.compactMap { $0.identifier ?? $0.label }.sorted()
            if let lastSystem, lastSystem != system {
                let gone = Set(lastSystem).subtracting(system).sorted(), came = Set(system).subtracting(lastSystem).sorted()
                systemChanges.append("\(t): Apple items -[\(gone.joined(separator: ","))] +[\(came.joined(separator: ","))]")
            }
            lastSystem = system
        }
        let sorted = intervals.dropFirst().sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        print("watch: \(samples) samples in \(fmt(duration)) s (median interval \(ms(median)), max \(ms(sorted.last ?? 0)))")
        print("hidden-app transitions: \(flashes.isEmpty ? "none" : "")")
        for line in flashes { print("  \(line)") }
        print("Apple item changes: \(systemChanges.isEmpty ? "none" : "")")
        for line in systemChanges { print("  \(line)") }
    }

    // MARK: assess

    static func assess(_ controller: MenuBarController, _ args: Arguments) throws {
        guard let mode = args.positionals.first, ["on", "off"].contains(mode) else { throw CLIError.usage("assess on|off") }
        if let reason = AssessmentModeController.unsupportedReason { throw CLIError(code: .unsupported, message: reason) }
        let start = Date()
        if mode == "off" {
            _ = try Holder.update { $0.explicitAllow = nil; $0.hidden = []; $0.presenting = [] }
            let stopped = Holder.live() == nil || Holder.stop()
            print("assessment mode released (\(ms(Date().timeIntervalSince(start))))\(stopped ? "" : "; the holder did not exit")")
            return
        }
        var allow = Set(args.list("allow") ?? [])
        if args.flag("allow-running") { allow.formUnion(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }
        allow.subtract(args.list("except") ?? [])
        let system: [AssessmentSystemItem]
        switch args.option("system") ?? "all" {
        case "all": system = AssessmentSystemItem.allCases
        case "none": system = []
        case let names:
            system = try names.split(separator: ",").map { name in
                guard let item = AssessmentSystemItem(name: String(name)) else {
                    throw CLIError.usage("unknown system item \(name); one of \(AssessmentSystemItem.allCases.map(\.description).joined(separator: ", "))")
                }
                return item
            }
        }
        let applied = try Holder.update { $0.explicitAllow = allow.sorted(); $0.systemItems = system.map(\.rawValue) }
        print("assessment mode on: \(applied?.allowCount ?? allow.count) apps and \(system.count) system items allowed (\(ms(Date().timeIntervalSince(start)))); holder pid \(Holder.live().map { String($0.pid) } ?? "?")")
    }

    // MARK: restore / forget

    static func restore(_ controller: MenuBarController, _ args: Arguments) throws {
        if let path = args.option("baseline") {
            try controller.requireWriteGrant(.table)
            let baseline = try PositionTable(plist: PlistValue.decode(propertyList: Data(contentsOf: URL(fileURLWithPath: path))))
            let (_, _, bar) = try controller.resolvedBar()
            let outcome = try controller.table.restore(toBaseline: baseline, present: bar?.presentKeys ?? [])
            for replay in outcome.replayed { print("table   restored \(replay.key) = \(replay.value.map(describe) ?? "absent") (from \(path))") }
            for skip in outcome.skipped { print("table   SKIPPED  \(skip.key): \(skip.reason)") }
            if outcome.replayed.isEmpty, outcome.skipped.isEmpty { print("every common entry already matches \(path)") }
            return
        }
        let report = controller.restore(scope: args.flag("tracked-only") ? .trackedOnly : .all, force: args.flag("force"))
        if report.table == nil, report.tracked == nil, report.failures.isEmpty { print("journal is empty; nothing to restore") }
        if let tracked = report.tracked {
            for replay in tracked.replayed { print("tracked restored \(replay.key) isAllowed = \(replay.value.map(describe) ?? "absent")") }
            for key in tracked.alreadyRestored { print("tracked already  \(key) holds its original value; dropped from the journal") }
            for skip in tracked.skipped {
                let journal = tracked.keptInJournal.contains(skip.key) ? "kept in the journal" : "dropped from the journal"
                print("tracked SKIPPED  \(skip.key): \(skip.reason); \(journal)")
            }
        }
        if let table = report.table {
            for change in table.changes { print("table   wrote    \(change)") }
            for key in table.restored { print("table   restored \(key) to its snapshot value") }
            for key in table.placed { print("table   placed   \(key) (not in the snapshot) next to its nearest snapshot neighbour") }
            for left in table.leftInPlace { print("table   left     \(left.key): \(left.reason)") }
            print(report.journalCleared ? "table   journal cleared" : "table   journal kept")
            if !report.confirmedByAX.isEmpty { print("table   AX confirms the order of \(report.confirmedByAX.map(\.rawValue).joined(separator: ", "))") }
            if !report.notChecked.isEmpty { print("table   not checked by AX (not drawn, or no unique AX signature): \(report.notChecked.map(\.rawValue).joined(separator: ", "))") }
        }
        if !report.failures.isEmpty { throw CLIError(code: .failure, message: report.failures.joined(separator: "; ")) }
    }

    static func describe(_ value: PlistValue) -> String {
        switch value {
        case .real(let number): fmt(number)
        case .integer(let number): String(number)
        case .bool(let flag): String(flag)
        case .string(let text): text
        default: String(describing: value)
        }
    }

    static func forget(_ controller: MenuBarController, _ args: Arguments) throws {
        if let bundleID = args.option("app") {
            try controller.requireWriteGrant(.tracked)
            let removed = try controller.allowance.forget(bundleID: bundleID, isRunning: MenuBarController.isRunning(bundleID))
            print(removed > 0 ? "removed \(removed) trackedApplications pair(s) for \(bundleID)" : "\(bundleID) is not tracked")
            return
        }
        guard !args.positionals.isEmpty else { throw CLIError.usage("forget <key>... | forget --app <bundleID>") }
        try controller.requireWriteGrant(.table)
        let keys = args.positionals.map(parseKey)
        let (_, _, bar) = try controller.resolvedBar()
        let changes = try controller.table.forget(keys, present: bar?.presentKeys ?? [])
        for change in changes { print("removed \(change.key) (was \(fmt(change.from)))") }
        if changes.isEmpty { print("no such entries") }
    }
}
