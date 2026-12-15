// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// Compiled with MenuBarControlCore by resolve.sh. No live menu bar or permissions.
import CryptoKit
import Foundation

@main
enum ResolveBenchmark {
    static func main() throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let bar = try JSONDecoder().decode(MenuBarSnapshot.self, from: Data(contentsOf: fixture.appending(path: "snapshot.json")))
        let table = try PositionTable(plist: PlistValue.decode(propertyList: Data(contentsOf: fixture.appending(path: "position-table.plist"))))
        try measure("recorded", bar: bar, table: table, samples: 250)
        let busy = generated(count: 44)
        try measure("busy", bar: busy.0, table: busy.1, samples: 80)
    }

    static func generated(count: Int) -> (MenuBarSnapshot, PositionTable) {
        var items = [DrawnItem(kind: .systemItem, frame: CGRect(x: 1900, y: 0, width: 100, height: 24),
                               ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 0)]
        var positions: [String: PlistValue] = ["module:Clock": .real(0)]
        for i in 1...count {
            let app = "Example\(i)"
            let bundle = "org.example.\(app)"
            items.append(DrawnItem(kind: .statusItem, frame: CGRect(x: 1900 - 26 * i, y: 0, width: 26, height: 24),
                                   ownerPID: Int32(i + 1), bundleID: bundle, bundlePath: "/Applications/\(app).app",
                                   executableName: app, childIndex: i))
            positions["status:\(bundle)::Main"] = .real(Double(100 + 26 * (i - 1)))
            positions["status:\(bundle)::Old"] = .real(Double(4000 + i))
        }
        return (MenuBarSnapshot(agentPID: 1, barFrame: nil, items: items), PositionTable(raw: positions))
    }

    static func measure(_ name: String, bar: MenuBarSnapshot, table: PositionTable, samples: Int) throws {
        let reference = ItemResolver.resolve(bar, table: table)
        guard reference.items.allSatisfy(\.isUnambiguous) else { throw Failure.unresolved }
        let expected = reference.items.map(\.key)
        var times = [Double]()
        for i in 0..<(samples + 10) {
            let start = ContinuousClock.now
            let result = ItemResolver.resolve(bar, table: table)
            let elapsed = start.duration(to: .now)
            guard result.items.map(\.key) == expected else { throw Failure.changed }
            if i >= 10 { times.append(elapsed / .milliseconds(1)) }
        }
        times.sort()
        let median = (times[(samples - 1) / 2] + times[samples / 2]) / 2
        let p95 = times[Int(ceil(Double(samples) * 0.95)) - 1]
        let ms = String(format: "median %.3f ms, p95 %.3f ms", median, p95)
        let bytes = try JSONEncoder().encode(expected.map { $0?.rawValue })
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        print("\(name) (\(bar.items.count) children, \(table.raw.count) keys, \(samples) samples): \(ms), SHA-256 \(hash)")
    }

    enum Failure: Error { case unresolved, changed }
}
