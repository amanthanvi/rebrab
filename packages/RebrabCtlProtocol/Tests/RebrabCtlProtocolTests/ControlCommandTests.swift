//
//  ControlCommandTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import RebrabCtlProtocol
import Testing

struct ControlCommandTests {
    private let display = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
    private let release = "com.amanthanvi.rebrab"

    // Parsing.swift and SettingsURIParser.swift are test-only links to the shipping sources.
    @Test("Every v1 command agrees with the CLI table, including the ordinary host for toggle-setting")
    func commandTable() throws {
        #expect(ControlCommand.allCases.count == 14)
        #expect(Command.all.map(\.name).sorted() == ControlCommand.allCases.map(\.rawValue).sorted())
        for row in Command.all {
            let command = try #require(ControlCommand(rawValue: row.name))
            let shape = command.shape
            #expect(command.host == row.host)
            #expect(shape.values.map(\.rawValue) == row.valueParams)
            #expect(shape.flags.map(\.rawValue) == row.flagParams)
            #expect(shape.exactlyOneOf.map(\.rawValue) == row.exactlyOneOf)
            #expect((shape.requirement == .approvalRequired) == row.needsAuth)
        }
    }

    @Test("Both parsers bind the same fields and the typed host route needs the expected approval")
    func binding() throws {
        let routes: [([String], SettingsURIRoute, ControlReply.Requirement)] = [
            (["authorize"], .authorize, .authorize),
            (["toggle-thawbar"], .toggleThawBar, .approvalRequired),
            (["dump-items"], .dumpItems(callback: nil), .approvalRequired),
            (["set", "unknown=1=2"], .set(key: "unknown", value: "1=2", displayUUID: nil), .approvalRequired),
            (["set", "--display", display, "value=300", "key=gridColumns"],
             .set(key: "gridColumns", value: "300", displayUUID: display), .approvalRequired),
            (["toggle-setting", "showOnHover"], .toggle(key: "showOnHover", displayUUID: nil), .approvalRequired),
            (["toggle-setting", "key=useThawBar", "--display", display],
             .toggle(key: "useThawBar", displayUUID: display), .approvalRequired),
            (["reveal-item", "--bundle", "org.test"], .revealItem(bundle: "org.test", itemID: nil, hold: false), .approvalRequired),
            (["reveal-item", "--item-id", "app:1"], .revealItem(bundle: nil, itemID: "app:1", hold: false), .approvalRequired),
            (["reveal-item", "--item-id", "-Helper:Item-0"], .revealItem(bundle: nil, itemID: "-Helper:Item-0", hold: false), .approvalRequired),
            (["search"], .action(.search), .noApprovalRequired),
            (["open-settings"], .action(.openSettings), .noApprovalRequired),
            (["toggle-hidden"], .action(.toggleHidden), .noApprovalRequired),
            (["toggle-always-hidden"], .action(.toggleAlwaysHidden), .noApprovalRequired),
            (["toggle-application-menus"], .action(.toggleApplicationMenus), .noApprovalRequired),
            (["toggle-zen-mode"], .action(.toggleZenMode), .noApprovalRequired),
            (["toggle-layout-editor"], .action(.toggleLayoutEditor), .noApprovalRequired),
        ]
        for (args, route, requirement) in routes {
            let request = try checkRoundTrip(args, requirement)
            let parsed = try #require(try parse(args))
            var url = URLComponents()
            url.scheme = "rebrab"
            url.host = parsed.host
            url.queryItems = parsed.query
            let plainURL = try #require(url.url)
            let hostRequest = SettingsURIParser.parse(plainURL)
            #expect(hostRequest.route == route)
            #expect(hostRequest.requiresAuthorization == (requirement == .approvalRequired || requirement == .authorize))
            #expect(request.namedBuild == nil)
        }
    }

    @Test("Only restore names a signed build. Explicit Test is incompatible before sending")
    func restore() throws {
        for build in [ControlBuild.release, .development] {
            let request = try checkRoundTrip(["restore-per-app-hides", "--build", build.rawValue], .teamSignedCLI)
            #expect(request.namedBuild == build)
            #expect(request.command.host == "restore-per-app-hides")
            #expect(request.fields == [.build: build.rawValue])
        }
        #expect(throws: ControlResult.SendFailure.incompatibleBuild) {
            try ControlRequest(arguments: ["restore-per-app-hides", "--build", release + "-test"])
        }
    }

    private func checkRoundTrip(_ args: [String], _ requirement: ControlReply.Requirement) throws -> ControlRequest {
        let request = try ControlRequest(arguments: args)
        let parsed = try #require(try parse(args))
        #expect(request.command.host == parsed.host)
        #expect(request.requirement == requirement)
        #expect(request.fields.count == parsed.query.count)
        for item in parsed.query {
            let field = try #require(ControlField(rawValue: item.name))
            #expect(request.fields[field] == item.value)
        }
        let greeting = try #require(ControlGreeting(scheme: .rebrab, nonce: String(repeating: "a", count: 32)))
        let raw = try #require(request.encoded(for: greeting))
        #expect(ControlURL(decoding: raw, scheme: .rebrab) == .request(greeting, request))
        return request
    }

    @Test("Malformed local input has a fixed usage failure with no echoed values")
    func usage() {
        let inputs = [
            [], ["--help"], ["SET"], ["get"], ["toggle", "name"], ["hold"], ["list-items"],
            ["search", "--query", "secret"], ["toggle-hidden", "--build", release], ["dump-items", "--callback", "x"],
            ["set"], ["set", ""], ["set", "key=x"], ["set", "value=y"], ["set", "=x"], ["set", "x="], ["set", "--unknown=x"],
            ["set", "a=b", "x=y"], ["set", "a=b", "key=c"], ["set", "key=x", "value=y", "value=y"],
            ["set", "x=y", "--display"], ["set", "x=y", "--display", ""], ["set", "x=y", "--display", "not-uuid"],
            ["set", "x=y", "--display", display.lowercased()], ["set", "x=y", "--display", display, "--display", display],
            ["toggle-setting", "--display", display], ["toggle-setting", "x", "key=y"], ["toggle-setting", "y=z"],
            ["toggle-setting", ""], ["toggle-setting", "-display"], ["toggle-setting", "x", "--display=" + display],
            ["reveal-item"], ["reveal-item", "--bundle"], ["reveal-item", "--bundle", ""],
            ["reveal-item", "--bundle", "--item-id"], ["reveal-item", "--item-id", "--hold"],
            ["reveal-item", "--bundle", "a", "--bundle", "a"], ["reveal-item", "--bundle", "a", "--item-id", "b"],
            ["reveal-item", "--item-id", "a", "--hold"], ["reveal-item", "bundle=x"],
            ["restore-per-app-hides"], ["restore-per-app-hides", "--build", release + ".other"],
            ["restore-per-app-hides", "--build", release, "--build", release],
            ["set", "x=" + String(repeating: "x", count: 9000)],
        ]
        for args in inputs {
            #expect(throws: ControlResult.SendFailure.usage) { try ControlRequest(arguments: args) }
        }
    }
}
