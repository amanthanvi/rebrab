import AppKit
import MenuBarControlCore
import UniformTypeIdentifiers

/// Shows the open panel in the target's Preferences folder, with only the one file enabled.
@MainActor
public enum GrantPanel {
    private final class OnlyFile: NSObject, NSOpenSavePanelDelegate {
        let path: String
        init(path: String) { self.path = path }
        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            url.hasDirectoryPath || GrantStore.samePath(url.path, path)
        }
    }

    /// Runs the panel modally and stores a bookmark for the picked file unless `shouldStore` returns `false`.
    public static func run(
        for target: GrantTarget,
        store: GrantStore,
        shouldStore: () -> Bool = { true }
    ) throws -> URL {
        let container = target.container(home: store.home)
        let fileName = (container.plistPath as NSString).lastPathComponent
        let application = NSApplication.shared
        // A command-line process never ran NSApplication.run(); finish launching so AppKit's event and
        // Accessibility machinery is up while the panel runs modally.
        if !application.isRunning { application.finishLaunching() }
        let previousPolicy = application.activationPolicy()
        application.setActivationPolicy(.regular)
        application.activate()
        defer { application.setActivationPolicy(previousPolicy) }

        let panel = NSOpenPanel()
        let delegate = OnlyFile(path: container.plistPath)
        panel.delegate = delegate
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: container.preferencesDirectory, isDirectory: true)
        panel.title = "Allow Rebrab to change the menu bar"
        panel.prompt = "Allow"
        panel.message = target == .table
            ? "Select \(fileName) so Rebrab can change the order of menu bar items."
            : "Select \(fileName) so Rebrab can allow or hide apps in the menu bar."
        let response = panel.runModal()
        withExtendedLifetime(delegate) {}
        guard response == .OK, let url = panel.url else { throw GrantError.cancelled }
        return try storePicked(url: url, for: target, store: store, shouldStore: shouldStore)
    }

    /// Stores a bookmark for a picked file unless `shouldStore` returns `false`
    /// (for example, when Reset Permissions began while the open panel was running).
    @discardableResult
    public static func storePicked(
        url: URL,
        for target: GrantTarget,
        store: GrantStore,
        shouldStore: () -> Bool = { true }
    ) throws -> URL {
        guard shouldStore() else { throw GrantError.cancelled }
        try store.store(pickedURL: url, for: target)
        return url
    }
}
