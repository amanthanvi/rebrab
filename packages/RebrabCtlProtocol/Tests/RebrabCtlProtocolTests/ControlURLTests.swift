//
//  ControlURLTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import RebrabCtlProtocol
import Testing

struct ControlURLTests {
    private let nonce = "0123456789abcdef0123456789abcdef"
    private let display = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
    private var prefix: String { "rebrab://ctl-v1/\(nonce)/" }

    private func classify(_ raw: String) -> ControlURL {
        ControlURL(decoding: Data(raw.utf8), scheme: .rebrab)
    }

    @Test("The v1 path uses the CLI name and fields in table order for both greeting schemes")
    func canonical() throws {
        let cases: [([String], String)] = [
            (["open-settings"], "open-settings"),
            (["toggle-setting", "--display", display, "key=useThawBar"], "toggle-setting?key=useThawBar&display=\(display)"),
            (["set", "--display", display, "key=x", "value=+.~_-/=& #?%:"],
             "set?key=x&value=%2B.~_-%2F%3D%26%20%23%3F%25%3A&display=\(display)"),
            (["reveal-item", "--item-id", "App:é🔎"], "reveal-item?item-id=App%3A%C3%A9%F0%9F%94%8E"),
            (["set", "a=e\u{301}"], "set?key=a&value=e%CC%81"),
            (["set", "a=\u{301}"], "set?key=a&value=%CC%81"),
            (["set", "a=%26x"], "set?key=a&value=%2526x"),
        ]
        for scheme in [ControlGreeting.Scheme.rebrab, .test] {
            let greeting = try #require(ControlGreeting(scheme: scheme, nonce: nonce))
            for (args, tail) in cases {
                let request = try ControlRequest(arguments: args)
                let raw = Data("\(scheme.rawValue)://ctl-v1/\(nonce)/\(tail)".utf8)
                #expect(request.encoded(for: greeting) == raw)
                #expect(ControlURL(decoding: raw, scheme: scheme) == .request(greeting, request))
                let other: ControlGreeting.Scheme = scheme == .test ? .rebrab : .test
                #expect(ControlURL(decoding: raw, scheme: other) == .invalid(nonce: nonce))
            }
        }
    }

    @Test("Only the authority reserves a URL. Plain routes may carry similar data")
    func ordinary() throws {
        for escape in ["%25", "%2525", "%252525", "%" + String(repeating: "25", count: 3000)] {
            let userInfo = "rebrab://account\(escape)tag@search"
            let url = try #require(URL(string: userInfo))
            #expect(SettingsURIParser.parse(url).route == .action(.search))
            #expect(classify(userInfo) == .ordinary)
        }
        for raw in [
            "", "rebrab://set?key=x&value=ctl-v1", "rebrab://search?query=rebrab://ctl-v1/\(nonce)/search",
            "rebrab://set/ctl-v2/", "rebrab://not-ctl-v1", "rebrab://ctl", "rebrab://%73earch",
            "rebrab://restore-per-app-hides?build=com.amanthanvi.rebrab",
            "rebrab://search?query=" + String(repeating: "q", count: 9000),
        ] {
            #expect(classify(raw) == .ordinary)
        }
    }

    @Test("Future versions and malformed reserved authorities cannot fall through to a plain action")
    func reserved() {
        for head in [
            "rebrab://ctl-", "rebrab://ctl-v2", "rebrab://ctl-v01", "rebrab://ctl-v1.", "rebrab://CTL-V1",
            "rebrab://ctl-v1:80", "rebrab://ctl-v1@search", "rebrab://user:pass@ctl-v1", "rebrab://x@ctl-v1@set",
            "rebrab://%63tl%2Dv1", "rebrab://c%54L-v1", "rebrab://ctl-v1%40search", "rebrab://%63tl-v1%",
            "rebrab://%252563tl-v1@search", "rebrab://%2525%2536%2533tl-v1@search",
            "rebrab://[ctl-v1]", "rebrab://%2563tl-v1@search", "rebrab: //ctl-v1",
            "rebrab://c\ttl-v1", "rebrab://ctl-\u{301}", "rebrab://ｃｔｌ-v1", "rebrab://ctl-v1 ",
            "rebrab:/ctl-v1", "rebrab:///ctl-v1", "rebrab:ctl-v1", "rebrab:\\\\ctl-v1",
            "REBRAB://ctl-v1", "https://ctl-v1", "//ctl-v1",
        ] {
            #expect(classify(head + "/\(nonce)/search") == .invalid(nonce: nonce))
        }
        for head in ["rebrab://ctl-v1", "rebrab://ctl-v1/", "rebrab://ctl-v3?x=1", "rebrab://ctl-v1#search"] {
            #expect(classify(head) == .invalid(nonce: nil))
        }
        let credentials = String(repeating: "a", count: ControlURL.maximumBytes)
        #expect(classify("rebrab://\(credentials)@ctl-v1/\(nonce)/search") == .invalid(nonce: nil))
    }

    @Test("Only an exact nonce dispatches, and malformed commands retain the recognizable nonce")
    func malformedPath() {
        let head = "rebrab://ctl-v1/"
        for bad in ["", String(nonce.dropLast()), nonce + "a", "g" + nonce.dropFirst()] {
            #expect(classify(head + bad + "/search") == .invalid(nonce: nil))
        }
        for bad in [nonce.uppercased(), "%30" + nonce.dropFirst()] {
            #expect(classify(head + bad + "/search") == .invalid(nonce: nonce))
        }
        #expect(classify(head + nonce) == .invalid(nonce: nonce))
        for tail in [
            "", "/search", "search/", "search?", "search#", "search#x", "search\n", "search\0",
            "search?query=x", "search?layout=compact", "SEARCH", "%73earch", "search/../set", "get", "list-items",
            "toggle?key=x", "toggle-swap", "item-hints", "apply-profile", "proxy-press", "authorize?bundleId=x",
            "dump-items?callback=x", "reveal-item?bundle=x&hold=true", "reveal-item?item-id=x&bundle=y",
            "restore-per-app-hides", "restore-per-app-hides?build=com.amanthanvi.rebrab-test",
            "restore-per-app-hides?build=com.amanthanvi.rebrab.DEV",
        ] {
            #expect(classify(prefix + tail) == .invalid(nonce: nonce))
        }
    }

    @Test("No unknown, missing, reordered, repeated or empty fields")
    func malformedQuery() {
        for query in [
            "", "key=x", "value=x", "key=&value=x", "key=x&value=", "key&value=", "key=x&value", "key=x&=y",
            "key=x&value=y&", "&key=x&value=y", "key=x&&value=y", "key=x&value=y&callback=",
            "value=y&key=x", "display=\(display)&key=x&value=y", "key=x&display=\(display)&value=y",
            "Key=x&value=y", "%6Bey=x&value=y", "key=x&value=y&key=x", "key=x&value=y&value=z",
            "key=x&value=y&display=\(display)&display=\(display)", "key=x&value=y&display=\(display.lowercased())",
            "key=x&value=y&display=bad", "key=x&value=y&build=z", "key=x&value=y&bundleId=z",
        ] {
            #expect(classify(prefix + "set?" + query) == .invalid(nonce: nonce))
        }
    }

    @Test("Only uppercase, necessary escapes and valid UTF-8 without controls round trip")
    func escapes() {
        let head = prefix + "set?key=x&value="
        for bad in [
            "%", "%0", "%Q1", "%1g", "%2b", "%c3%a9", "%61", "%7E", "%2D", "%2E", "%5F",
            "+", "=", " ", "/", "?", "#", "é", "%80", "%FF", "%C0%AF", "%E2%82", "%ED%A0%80", "%F4%90%80%80",
            "%00", "%09", "%0A", "%0D", "%1F", "%7F", "%C2%80", "%C2%9F", "%E2%80%AE", "%E2%80%A8", "%E2%80%A9",
        ] {
            #expect(classify(head + bad) == .invalid(nonce: nonce))
        }
        for bad in ["\0", "\n", "\r", "\u{7F}", "\u{80}", "\u{202E}", "\u{2028}", "\u{2029}"] {
            #expect(throws: ControlResult.SendFailure.usage) { try ControlRequest(arguments: ["set", "x=" + bad]) }
        }
        let nonASCII = Data(head.utf8) + Data([0xFF])
        #expect(ControlURL(decoding: nonASCII, scheme: .rebrab) == .invalid(nonce: nonce))
    }

    @Test("Decoded byte limits apply before sending and after percent decoding")
    func limits() throws {
        let greeting = try #require(ControlGreeting(scheme: .rebrab, nonce: nonce))
        let key = String(repeating: "€", count: 85)
        let value = String(repeating: "🔎", count: 256)
        let cases = [
            ["set", key + "=" + value, "--display", display],
            ["reveal-item", "--bundle", key],
            ["reveal-item", "--item-id", value],
        ]
        for args in cases {
            let request = try ControlRequest(arguments: args)
            let raw = try #require(request.encoded(for: greeting))
            #expect(ControlURL(decoding: raw, scheme: .rebrab) == .request(greeting, request))
        }
        for args in [["set", key + "x=y"], ["set", "x=" + value + "x"], ["reveal-item", "--bundle", key + "x"], ["reveal-item", "--item-id", value + "x"]] {
            #expect(throws: ControlResult.SendFailure.usage) { try ControlRequest(arguments: args) }
        }
        for (field, count) in [("toggle-setting?key=", 256), ("reveal-item?bundle=", 256), ("reveal-item?item-id=", 1025), ("set?key=x&value=", 1025)] {
            #expect(classify(prefix + field + String(repeating: "%2B", count: count)) == .invalid(nonce: nonce))
        }
        #expect(ControlURL.maximumBytes == 8192)
        #expect(classify(prefix + String(repeating: "x", count: 9000)) == .invalid(nonce: nonce))
    }
}
