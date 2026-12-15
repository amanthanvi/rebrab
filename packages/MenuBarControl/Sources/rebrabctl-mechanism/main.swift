import AppKit
import Foundation
import MenuBarControl
import MenuBarControlCore

let usage = """
usage: rebrabctl-mechanism <command> [options]

  status [--json]                         private API support, grants, Accessibility, journal, holder
  list [--all] [--json]                   items MenuBarAgent draws, with their table keys
  grant <table|tracked>                   pick the protected file in an open panel (stores a bookmark)
  revoke <table|tracked|all>              stop access and delete stored bookmarks
  move <key> --before|--after <key>       reorder through the position table
  drag <key> --before|--after <key>       reorder with a synthesized ⌘-drag (explicit only; moves the pointer)
  hide <bundleID> [--per-app]             hide an app: Standard (assessment mode, default) or Per-app (trackedApplications);
  show <bundleID> [--per-app]             only one backend is active at a time
  present <key|bundleID> [--hold seconds] reveal a hidden app's item, AX-press it, wait for its menu to close, hide again
  assess on [--allow ids] [--allow-running] [--except ids] [--system names|all|none]
  assess off                              release assessment mode (also shows Standard-hidden apps)
  moves "<key> before|after <key>"...     several moves in one process
  restore [--tracked-only] [--force]      put the bar back to how it was before Rebrab first changed it,
                                          undoing later moves (trackedApplications first; the journal is cleared
                                          once AX confirms); --force also replays trackedApplications entries
                                          that changed since Rebrab wrote them
  restore --baseline <plist>              put back a saved table's values for drawn entries whose rank is unchanged
  journal ack-quarantine                  accept that an unreadable journal was moved aside (writes resume)
  journal discard-order                   drop the order journal without restoring (prints what it discards)
  forget <key>... | forget --app <bundleID>   remove entries of items/apps not on the bar (not journaled)

Keys are status:<location>::<name> or module:<name>; the status: prefix may be omitted.
Exit codes: 0 ok, 1 failed, 2 usage, 3 unsupported on this macOS, 4 missing grant or permission.
"""

@MainActor
func run(_ argv: [String]) throws {
    guard let command = argv.first else { throw CLIError.usage(usage) }
    let rest = Array(argv.dropFirst())
    let controller = MenuBarController(stateDirectory: State.directory)
    switch command {
    case "status": try Commands.status(controller, try Arguments(rest, valued: []))
    case "list": try Commands.list(controller, try Arguments(rest, valued: []))
    case "grant": try Commands.grant(controller, try Arguments(rest, valued: []))
    case "revoke": try Commands.revoke(controller, try Arguments(rest, valued: []))
    case "move": try Commands.move(controller, try Arguments(rest, valued: ["before", "after"]), drag: false)
    case "drag": try Commands.move(controller, try Arguments(rest, valued: ["before", "after"]), drag: true)
    case "hide": try Commands.setVisible(controller, try Arguments(rest, valued: []), visible: false)
    case "show": try Commands.setVisible(controller, try Arguments(rest, valued: []), visible: true)
    case "present": try Commands.present(controller, try Arguments(rest, valued: ["hold"]))
    case "assess": try Commands.assess(controller, try Arguments(rest, valued: ["allow", "except", "system"]))
    case "restore": try Commands.restore(controller, try Arguments(rest, valued: ["baseline"]))
    case "journal": try Commands.journal(controller, try Arguments(rest, valued: []))
    case "moves": try Commands.moves(controller, try Arguments(rest, valued: []))
    case "forget": try Commands.forget(controller, try Arguments(rest, valued: ["app"]))
    case "_hold": Holder.run()
    case "_dump": try Commands.dump(controller, try Arguments(rest, valued: []))
    case "_watch": try Commands.watch(controller, try Arguments(rest, valued: ["seconds", "hidden"]))
    case "help", "--help", "-h": print(usage)
    default: throw CLIError.usage("unknown command \(command)\n\n\(usage)")
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
    exit(ExitCode.ok.rawValue)
} catch let error as CLIError {
    stderr("error: \(error.message)")
    exit(error.code.rawValue)
} catch let error as ControlError {
    stderr("error: \(error)")
    if case .grantMissing = error { exit(ExitCode.notPermitted.rawValue) }
    exit(ExitCode.failure.rawValue)
} catch let error as PreferenceError {
    stderr("error: \(error)")
    if case .unsupported = error { exit(ExitCode.unsupported.rawValue) }
    if case .accessDenied = error { exit(ExitCode.notPermitted.rawValue) }
    exit(ExitCode.failure.rawValue)
} catch let error as AXReadError {
    stderr("error: \(error)")
    exit(error == .notTrusted ? ExitCode.notPermitted.rawValue : ExitCode.failure.rawValue)
} catch let error as AssessmentError {
    stderr("error: \(error)")
    if case .unsupported = error { exit(ExitCode.unsupported.rawValue) }
    exit(ExitCode.failure.rawValue)
} catch {
    stderr("error: \(error)")
    exit(ExitCode.failure.rawValue)
}
