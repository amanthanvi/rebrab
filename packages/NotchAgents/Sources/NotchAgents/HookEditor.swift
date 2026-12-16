//
//  HookEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Foundation

enum HookProblem: Error, Equatable {
    case invalidJSON, tooLarge, alreadyInstalled, modified, disabled, unsafePath, unsupportedCodex
    case unsafeTarget, changed, backup, write, recovery(String)
}

struct HookSpec: Equatable, Sendable {
    struct Handler: Encodable {
        let type = "command"
        let command: String
        let args: [String]?
        let async: Bool?
        let timeout: Int
    }

    struct Group: Encodable {
        let matcher: String?
        let hooks: [Handler]
    }

    let owner: HookOwner
    let agent: Agent
    let helper: String
    let working: Bool
    // Older installations may contain only Stop and Interrupt. Removal must
    // preview exactly the groups present, without inventing a missing event.
    var includesPermission = true

    var events: [HookEvent] {
        agent.events.filter { ($0 != .request || working) && ($0 != .permission || includesPermission) }
    }

    func group(_ event: HookEvent) -> Group {
        let args = HookInvocation(owner: owner, agent: agent, event: event).arguments
        let handler: Handler
        if agent == .claude {
            handler = Handler(command: helper, args: args, async: nil, timeout: 1)
        } else {
            let command = ([helper] + args).joined(separator: " ")
            handler = Handler(command: command, args: nil, async: true, timeout: event == .interrupt ? 3 : 5)
        }
        return Group(matcher: event.matcher, hooks: [handler])
    }

    func preview() throws -> String {
        let groups = Dictionary(uniqueKeysWithValues: events.map { ($0.rawValue, [group($0)]) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let preview = try String(data: encoder.encode(["hooks": groups]), encoding: .utf8) else { throw HookProblem.invalidJSON }
        return preview
    }

    func validatePath() throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/-")
        guard helper.hasPrefix("/"), helper.hasSuffix("/Contents/Helpers/rebrab-agent-hook"),
              helper.unicodeScalars.allSatisfy({ allowed.contains($0) || (agent == .claude && $0 == " ") })
        else { throw HookProblem.unsafePath }
    }
}

enum HookEditor {
    private struct Match {
        let spec: HookSpec
        let nodes: [HookEvent: HookJSON.Node]
    }

    static func owned(in data: Data, agent: Agent, owner: HookOwner) throws -> HookSpec? {
        try matches(in: HookJSON(data), agent: agent, owner: owner)?.spec
    }

    static func add(_ spec: HookSpec, to original: Data?) throws -> Data {
        try spec.validatePath()
        let bytes = original ?? Data("{}".utf8)
        let json = try HookJSON(bytes)
        if spec.agent == .claude, let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
            guard object["disableAllHooks"] as? Bool != true,
                  object["allowManagedHooksOnly"] as? Bool != true else { throw HookProblem.disabled }
        }
        guard try matches(in: json, agent: spec.agent, owner: spec.owner) == nil else { throw HookProblem.alreadyInstalled }
        var result = bytes
        if json.root["hooks"] == nil {
            result = json.root.inserting(#""hooks":{}"#, in: result)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for event in spec.events {
            guard let hooks = try HookJSON(result).root["hooks"] else { throw HookProblem.invalidJSON }
            guard let group = try String(data: encoder.encode(spec.group(event)), encoding: .utf8) else { throw HookProblem.invalidJSON }
            if let entries = hooks[event.rawValue] {
                result = entries.inserting(group, in: result)
            } else {
                result = hooks.inserting(#""\#(event.rawValue)":[\#(group)]"#, in: result)
            }
        }
        guard try owned(in: result, agent: spec.agent, owner: spec.owner) == spec else { throw HookProblem.modified }
        return result
    }

    /// Remove only exact groups. The backup tells us which empty containers predate installation.
    static func remove(_ spec: HookSpec, from current: Data, original: Data?) throws -> Data? {
        let json = try HookJSON(current)
        guard let found = try matches(in: json, agent: spec.agent, owner: spec.owner), found.spec == spec,
              let hooks = json.root["hooks"] else { throw HookProblem.modified }
        let originalHooks = try original.map { try HookJSON($0).root["hooks"] } ?? nil
        var result = current
        // Work from the end so removing one group doesn't invalidate earlier byte offsets.
        for array in hooks.children.reversed() {
            guard let name = array.key, let event = HookEvent(rawValue: name),
                  let node = found.nodes[event] else { continue }
            if array.children.count == 1, originalHooks?[name] == nil {
                guard let updated = try HookJSON(result).root["hooks"] else { throw HookProblem.modified }
                result = try updated.removing(array, in: result)
            } else {
                result = try array.removing(node, in: result)
            }
        }
        let root = try HookJSON(result).root
        if let empty = root["hooks"], empty.children.isEmpty, originalHooks == nil {
            result = try root.removing(empty, in: result)
        }
        if original == nil, result == Data("{}".utf8) { return nil }
        return result
    }

    private static func matches(in json: HookJSON, agent: Agent, owner: HookOwner) throws -> Match? {
        var nodes: [HookEvent: HookJSON.Node] = [:]
        var helper: String?
        for array in json.root["hooks"]?.children ?? [] {
            for entry in array.children {
                let bytes = json.data.subdata(in: entry.value)
                guard let group = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let handlers = group["hooks"] as? [[String: Any]] else { throw HookProblem.invalidJSON }
                for handler in handlers {
                    guard let path = try ownedPath(handler, owner: owner) else { continue }
                    guard let event = HookEvent(rawValue: array.key ?? ""), agent.events.contains(event),
                          nodes[event] == nil, helper == nil || path == helper else { throw HookProblem.modified }
                    let spec = HookSpec(owner: owner, agent: agent, helper: path, working: false)
                    try spec.validatePath()
                    let expected = try JSONEncoder().encode(spec.group(event))
                    let canonical = try JSONSerialization.jsonObject(with: expected)
                    guard try JSONSerialization.data(withJSONObject: group, options: .sortedKeys)
                        == JSONSerialization.data(withJSONObject: canonical, options: .sortedKeys) else { throw HookProblem.modified }
                    helper = path
                    nodes[event] = entry
                }
            }
        }
        guard let helper else { return nil }
        var spec = HookSpec(owner: owner, agent: agent, helper: helper, working: nodes[.request] != nil)
        if agent == .codex { spec.includesPermission = nodes[.permission] != nil }
        guard Set(spec.events) == Set(nodes.keys) else { throw HookProblem.modified }
        return Match(spec: spec, nodes: nodes)
    }

    private static func ownedPath(_ handler: [String: Any], owner: HookOwner) throws -> String? {
        let command = handler["command"] as? String ?? ""
        let args = handler["args"] as? [String] ?? []
        let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init) + args
        guard tokens.contains(HookInvocation.marker), tokens.contains(owner.rawValue) else { return nil }
        guard let path = tokens.first else { throw HookProblem.modified }
        return args.isEmpty ? path : command
    }
}
