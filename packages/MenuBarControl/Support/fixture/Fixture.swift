// Fixture status-item app for physical passes. Reads its items from Info.plist `RebrabFixtureItems`, one
// "title|autosaveName|options" string each:
// - an empty autosaveName leaves the item unnamed, so MenuBarAgent keys it Item-N;
// - options, comma-separated, may be empty or left out:
//   - `image`: the item draws an SF Symbol and no title, so its AX title is empty (the title field is then unused);
//   - `hide`: SIGUSR1 flips the item's isVisible, as an app hiding its own item does;
//   - `remove`: SIGUSR2 removes the item from the bar for good, as an app removing its item does;
//   - `grow`: SIGHUP lengthens the item's title by three characters, so the bar runs out of room on its left, a step at a time.
// Each item opens a small menu, so `present` can see a menu open.
import AppKit

final class FixtureDelegate: NSObject, NSApplicationDelegate {
    struct Spec {
        var title: String
        var autosaveName: String?
        var options: Set<String>

        init(_ spec: String) {
            let parts = spec.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            title = parts[0]
            autosaveName = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
            options = parts.count > 2 ? Set(parts[2].split(separator: ",").map(String.init)) : []
        }
    }

    var items: [(spec: Spec, item: NSStatusItem)] = []
    var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let specs = Bundle.main.object(forInfoDictionaryKey: "RebrabFixtureItems") as? [String] ?? ["FX|FX"]
        for spec in specs.map(Spec.init) {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let name = spec.autosaveName { item.autosaveName = name }
            if spec.options.contains("image") {
                item.button?.image = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)
                item.button?.setAccessibilityTitle(nil)
            } else {
                item.button?.title = spec.title
                item.button?.font = .monospacedSystemFont(ofSize: 12, weight: .heavy)
            }
            let menu = NSMenu()
            menu.addItem(withTitle: "Fixture \(spec.title)", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            items.append((spec, item))
        }
        on(SIGUSR1) { $0.items.filter { $0.spec.options.contains("hide") }.forEach { $0.item.isVisible.toggle() } }
        on(SIGUSR2) { delegate in
            for entry in delegate.items where entry.spec.options.contains("remove") {
                NSStatusBar.system.removeStatusItem(entry.item)
            }
            delegate.items.removeAll { $0.spec.options.contains("remove") }
        }
        on(SIGHUP) { $0.items.filter { $0.spec.options.contains("grow") }.forEach { $0.item.button?.title += "···" } }
    }

    private func on(_ signalNumber: Int32, _ handler: @escaping (FixtureDelegate) -> Void) {
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
        source.setEventHandler { [weak self] in self.map(handler) }
        source.resume()
        signalSources.append(source)
    }
}

let application = NSApplication.shared
let fixtureDelegate = FixtureDelegate()
application.delegate = fixtureDelegate
application.setActivationPolicy(.accessory)
application.run()
