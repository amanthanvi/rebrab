//
//  WidgetValidation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import UniformTypeIdentifiers

/// What is wrong with a widget, as the editor tells the person building it.
enum WidgetIssue: Equatable, Sendable {
    case emptyTitle
    case duplicateTitle
    case noOutput
    case missingInput(node: String)
    case cycle(node: String)
    case disallowedAction(node: String)
    case conflictingIDs
    case weatherSetup(node: String)
    case libraryIsReadOnly

    var message: String {
        switch self {
        case .emptyTitle: String(localized: "Give the widget a name.")
        case .duplicateTitle: String(localized: "Another widget already has this name.")
        case .noOutput: String(localized: "Add an icon, text or graph so the widget shows something. A menu alone never shows.")
        case .missingInput: String(localized: "A step reads from a step that no longer exists.")
        case .cycle: String(localized: "A step reads its own result, directly or through other steps.")
        case .disallowedAction: String(localized: "An action can’t run as it is. Check its target.")
        case .conflictingIDs: String(localized: "Two steps or menu entries have the same identifier.")
        case .weatherSetup: String(localized: "Enter a valid latitude and longitude and choose at least one weather reading.")
        case .libraryIsReadOnly: String(localized: "The saved widgets can’t be changed by this version of Rebrab.")
        }
    }
}

enum WidgetValidator {
    /// Every problem with the widget; empty means it can be saved and run.
    static func issues(in widget: WidgetDefinition, among others: [WidgetDefinition]) -> [WidgetIssue] {
        guard widget.hasDistinctIDs else { return [.conflictingIDs] }
        var issues: [WidgetIssue] = []
        let title = widget.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            issues.append(.emptyTitle)
        } else if others.contains(where: { $0.id != widget.id && isSameTitle($0.title, title) }) {
            issues.append(.duplicateTitle)
        }
        if !widget.nodes.contains(where: { $0.kind.showsInBar }) {
            issues.append(.noOutput)
        }
        let ids = Set(widget.nodes.map(\.id))
        for node in widget.nodes {
            let references = widget.references(of: node)
            if references.contains(where: { !ids.contains($0) }) {
                issues.append(.missingInput(node: node.id))
            }
            if case let .weather(settings) = node.kind, settings.address == nil { issues.append(.weatherSetup(node: node.id)) }
            // An action kind a later version saved is kept and can still be saved here; it is only refused when it runs.
            if actions(of: node).contains(where: { WidgetAction.runnableKinds.contains($0.kind) && !ActionPolicy.isAllowed($0) }) {
                issues.append(.disallowedAction(node: node.id))
            }
        }
        issues += cycles(in: widget)
        return issues
    }

    static func isSameTitle(_ first: String, _ second: String) -> Bool {
        first.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(second.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    /// The name with a number added until no other widget has it.
    static func uniqueTitle(_ wanted: String, among widgets: [WidgetDefinition], excluding id: UUID? = nil) -> String {
        let others = widgets.filter { $0.id != id }
        guard others.contains(where: { isSameTitle($0.title, wanted) }) else { return wanted }
        var number = 2
        while others.contains(where: { isSameTitle($0.title, "\(wanted) \(number)") }) {
            number += 1
        }
        return "\(wanted) \(number)"
    }

    private static func actions(of node: WidgetNode) -> [WidgetAction] {
        guard case let .menu(settings) = node.kind else { return [] }
        return settings.entries.compactMap(\.action)
    }

    private static func cycles(in widget: WidgetDefinition) -> [WidgetIssue] {
        enum Mark { case visiting, done }
        var marks: [String: Mark] = [:]
        var found: [WidgetIssue] = []
        func visit(_ id: String) {
            guard let node = widget.node(id) else { return }
            switch marks[id] {
            case .done: return
            case .visiting:
                found.append(.cycle(node: id))
                return
            case nil: break
            }
            marks[id] = .visiting
            for input in widget.references(of: node) {
                visit(input)
            }
            marks[id] = .done
        }
        for node in widget.nodes {
            visit(node.id)
        }
        return found
    }
}

/// What a menu entry may open. A widget's definition is data a person typed, so what it opens is
/// checked at the point it runs, not only when it was saved.
enum ActionPolicy {
    static let allowedURLSchemes: Set = ["http", "https", "mailto", "x-apple.systempreferences"]

    static func isAllowed(_ action: WidgetAction, fileSystem: any ActionFileSystem = DiskFileSystem()) -> Bool {
        switch action.kind {
        case WidgetAction.openURL:
            url(for: action) != nil
        case WidgetAction.openFile:
            fileURL(for: action, fileSystem: fileSystem) != nil
        case WidgetAction.runScript:
            scriptURL(for: action, fileSystem: fileSystem) != nil
        case WidgetAction.performShortcut:
            KeyboardShortcut.parse(action.target) != nil
        case WidgetAction.appearance:
            UtilityTarget.appearance(action.target).valid
        case WidgetAction.mute:
            UtilityTarget.change(action.target, onWord: "mute", offWord: "unmute") != nil
        case WidgetAction.desktopIcons:
            UtilityTarget.change(action.target, onWord: "hide", offWord: "show") != nil
        case WidgetAction.lockImmediately:
            action.target.isEmpty
        case WidgetAction.openTrash, WidgetAction.emptyTrash, WidgetAction.lockScreen, WidgetAction.beep:
            true
        default:
            false
        }
    }

    /// The program a run-script action runs: an absolute path to a regular, executable file that
    /// nobody but its owner can write to, after links and aliases are followed. AppleScript files are
    /// refused, since running one is a request to control other apps that nobody has agreed to.
    static func scriptURL(for action: WidgetAction, fileSystem: any ActionFileSystem = DiskFileSystem()) -> URL? {
        guard action.kind == WidgetAction.runScript else { return nil }
        let path = (action.target.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        // The path goes to the file system as it is: links are followed before any `..` is applied.
        guard path.hasPrefix("/"), !path.contains("\0"),
              let url = fileSystem.resolved(URL(fileURLWithPath: path)),
              !["scpt", "applescript", "scptd"].contains(url.pathExtension.lowercased()),
              let file = fileSystem.script(at: url), file.isAcceptable
        else { return nil }
        return url
    }

    /// A web, mail or System Settings link. A web link needs a host.
    static func url(for action: WidgetAction) -> URL? {
        guard action.kind == WidgetAction.openURL,
              let url = URL(string: action.target.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), allowedURLSchemes.contains(scheme)
        else { return nil }
        if scheme == "http" || scheme == "https", url.host(percentEncoded: false)?.isEmpty != false {
            return nil
        }
        return url
    }

    /// The file or app to open: an app, a plain folder, or a document. Anything that runs or installs
    /// when opened is refused whatever its permissions say: scripts, workflows, actions, installers,
    /// other bundles, launchers and internet locations.
    static func fileURL(for action: WidgetAction, fileSystem: any ActionFileSystem = DiskFileSystem()) -> URL? {
        guard action.kind == WidgetAction.openFile else { return nil }
        let path = (action.target.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        // A link is judged, and opened, as what it points at: a `notes.txt` that links to a workflow is a workflow.
        // A link or a Finder alias that can't be followed is refused.
        // The real disk follows links before `..` is applied, as opening the path would; a lexical
        // tidy first could land somewhere else.
        guard let url = fileSystem.resolved(URL(fileURLWithPath: path)),
              let kind = fileSystem.kind(at: url)
        else { return nil }
        switch kind {
        case .folder:
            return isPlainFolder(url) ? url : nil
        case .package:
            // Only an app is a bundle that is meant to be opened.
            return isApp(url) ? url : nil
        case let .file(isExecutable):
            return !isExecutable && !runsWhenOpened(url) ? url : nil
        }
    }

    /// An app: a bundle with the app extension, which isn't one of the types that run on being opened.
    private static func isApp(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "app"
    }

    /// A folder that is a plain folder. One whose extension names a bundle, a plug-in, an installer
    /// or anything else that runs or installs when opened is refused, known to the system or not.
    private static func isPlainFolder(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty { return true }
        if ext == "app" || refusedExtensions.contains(ext) { return false }
        // A folder that merely has a dot in its name is still a folder; a bundle type is not.
        guard let type = UTType(filenameExtension: ext, conformingTo: .directory) else { return true }
        return ![UTType.package, .bundle, .executable].contains { type.conforms(to: $0) }
    }

    /// Extensions that run or install when opened. Folders and files alike are refused under them.
    static let refusedExtensions: Set<String> = [
        "workflow", "action", "scptd", "scpt", "applescript", "pkg", "mpkg", "dist", "command", "sh", "zsh", "bash", "csh",
        "tcsh", "ksh", "tool", "terminal", "webloc", "inetloc", "fileloc", "ftploc", "url", "mobileconfig", "shortcut",
        "osax", "plugin", "saver", "prefpane", "jar", "pl", "py", "rb", "js", "jxa", "wflow", "bundle", "kext", "xpc",
        "appex", "framework", "qlgenerator", "mdimporter", "systemextension", "service", "dylib", "so",
    ]

    private static func runsWhenOpened(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if refusedExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return [UTType.script, .shellScript, .unixExecutable, .executable, .internetLocation, .package, .bundle]
            .contains { type.conforms(to: $0) }
    }
}

enum ActionFileKind: Equatable, Sendable {
    case folder
    /// A folder the system treats as one thing: an app, a plug-in, an installer.
    case package
    case file(isExecutable: Bool)
}

protocol ActionFileSystem: Sendable {
    func kind(at url: URL) -> ActionFileKind?
    /// What the path points at: every symbolic link in it followed, and a Finder alias followed to its
    /// target. Nil when a link or an alias can't be followed.
    func resolved(_ url: URL) -> URL?
    /// What a script file is, or nil when there is nothing there.
    func script(at url: URL) -> ScriptFile?
}

/// What a run-script action needs to know about its file. Anything that can't be read counts against it.
struct ScriptFile: Equatable, Sendable {
    var isRegular: Bool
    var isExecutable: Bool
    /// Whether anyone but the owner can write to it, so someone else could change what runs.
    var isWritableByOthers: Bool
    /// Whether the user or root owns it.
    var isOwnedByUserOrRoot: Bool
    /// Whether no one but the owner could swap it by changing its folder: the folder is owned by the user or root,
    /// and isn't writable by others, or is a sticky one (like /tmp) where others can't replace what isn't theirs.
    var isInSafeFolder: Bool

    var isAcceptable: Bool {
        isRegular && isExecutable && !isWritableByOthers && isOwnedByUserOrRoot && isInSafeFolder
    }

    /// Reads the answers off the file's mode and owner and its folder's mode.
    static func from(mode: mode_t, owner: uid_t, parentMode: mode_t, parentOwner: uid_t, isExecutable: Bool, user: uid_t) -> ScriptFile {
        ScriptFile(
            isRegular: mode & S_IFMT == S_IFREG,
            isExecutable: isExecutable,
            isWritableByOthers: mode & 0o022 != 0,
            isOwnedByUserOrRoot: owner == user || owner == 0,
            isInSafeFolder: (parentOwner == user || parentOwner == 0) && (parentMode & 0o022 == 0 || parentMode & mode_t(S_ISVTX) != 0)
        )
    }
}

extension ActionFileSystem {
    func resolved(_ url: URL) -> URL? { url.standardizedFileURL }
    func script(at _: URL) -> ScriptFile? { nil }
}

struct DiskFileSystem: ActionFileSystem {
    /// The most links followed in a row, so a loop ends.
    private static let linkLimit = 8

    func resolved(_ url: URL) -> URL? {
        guard var current = Self.realPath(url) else { return nil }
        for _ in 0 ... Self.linkLimit {
            // No symbolic link is left in the path, so this is true for a Finder alias alone. (It is also
            // true for a symbolic link, which is why `/tmp` must already read as `/private/tmp`.)
            guard let isAlias = (try? current.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile else { return nil }
            guard isAlias else { return current }
            // A Finder alias opens its target, so it is judged as the target.
            guard let target = try? URL(resolvingAliasFileAt: current, options: [.withoutMounting, .withoutUI]),
                  let next = Self.realPath(target)
            else { return nil }
            current = next
        }
        return nil
    }

    func script(at url: URL) -> ScriptFile? {
        var file = stat()
        var folder = stat()
        // Links are already followed, so the file itself is what is read. Anything unreadable fails closed.
        guard stat(url.path, &file) == 0, stat(url.deletingLastPathComponent().path, &folder) == 0 else { return nil }
        return ScriptFile.from(
            mode: file.st_mode,
            owner: file.st_uid,
            parentMode: folder.st_mode,
            parentOwner: folder.st_uid,
            isExecutable: FileManager.default.isExecutableFile(atPath: url.path),
            user: getuid()
        )
    }

    /// The path with every symbolic link followed, as the file system follows them: `/tmp` reads as
    /// `/private/tmp`. Nil when it leads nowhere or loops.
    private static func realPath(_ url: URL) -> URL? {
        guard let raw = realpath(url.path, nil) else { return nil }
        defer { free(raw) }
        return URL(fileURLWithPath: String(cString: raw))
    }

    func kind(at url: URL) -> ActionFileKind? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            // A folder whose package bit can't be read is refused rather than taken as plain.
            guard let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage else { return nil }
            return isPackage ? .package : .folder
        }
        return .file(isExecutable: FileManager.default.isExecutableFile(atPath: url.path))
    }
}

extension NodeKind {
    /// Whether the step puts something in the menu bar. A menu alone doesn't: it hangs off an item
    /// that something else draws.
    var showsInBar: Bool {
        switch self {
        case .icon, .text, .graph: true
        default: false
        }
    }
}
