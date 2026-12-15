//
//  OverflowSpacer.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

extension AppDelegate {
    /// Debug-only gate keeping `OverflowSpacer` out of Release builds (wringer 04#1.1).
    nonisolated static var shouldStartOverflowSpacer: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }

    func startDebugToolsIfNeeded() {
        #if DEBUG
            if Self.shouldStartOverflowSpacer { OverflowSpacer.shared.performSetup(with: appState) }
        #endif
    }
}

#if DEBUG
    import Cocoa
    import Combine
    import MenuBarModel
    import OSLog

    /// Debug-only instrument: can a wide spacer force the macOS 27 overflow chevron to
    /// appear inside the region Thaw manages instead of where the notch dictates?
    ///
    /// Compiled out of Release builds (wringer 04#1.1). In Debug builds, probes run only while
    /// Accessibility is trusted, cancel cleanly on teardown or trust loss, request only structural
    /// AX attributes, allowlist standard AX roles, and log at `.debug` level with private formatting.
    @MainActor
    final class OverflowSpacer {
        static let shared = OverflowSpacer()

        private weak var appState: AppState?
        private static let spacerAutosaveName = "Thaw.ControlItem.OverflowSpacer"

        private let logger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab",
            category: "OverflowSpacer"
        )
        private(set) var statusItem: NSStatusItem?
        private var cancellable: AnyCancellable?
        private var probeTask: Task<Void, Never>?

        var isTrusted: @MainActor () -> Bool
        var configuredWidthProvider: @MainActor () -> CGFloat
        var probeSleep: @MainActor (Duration) async throws -> Void
        var logSink: @MainActor (String) -> Void
        var axSource: OverflowSpacerAXSource

        init(
            isTrusted: @escaping @MainActor () -> Bool = { LiveAccessibilityTrust.isTrusted() },
            configuredWidth: @escaping @MainActor () -> CGFloat = {
                CGFloat(Defaults.store.double(forKey: Defaults.Key.debugOverflowSpacerWidth.rawValue))
            },
            probeSleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            axSource: OverflowSpacerAXSource = .live,
            logSink: (@MainActor (String) -> Void)? = nil
        ) {
            self.isTrusted = isTrusted
            self.configuredWidthProvider = configuredWidth
            self.probeSleep = probeSleep
            self.axSource = axSource
            let privateLogger = logger
            // Private Debug sink: never emits privacy: .public or writes to exported diagnostic logs (Sol 7).
            self.logSink = logSink ?? { message in
                privateLogger.debug("\(message, privacy: .private)")
            }
        }

        private func emit(_ message: String) {
            logSink(message)
        }

        private var isAuthorized: Bool {
            !Task.isCancelled && isTrusted()
        }

        /// Logs structural AX role and frame under the menu-bar-owning agents, three levels deep,
        /// requesting and logging zero AX text/identity attributes (wringer 04#1.1, RC8, Sol 7).
        private func dumpMenuBarTrees(context: String) {
            guard isAuthorized else {
                emit("dump (\(context)): AX not trusted")
                return
            }
            for bundleID in [SharedConstants.menuBarHostingBundleID, "com.apple.systemuiserver"] {
                guard isAuthorized else { return }
                guard let roots = axSource.menuBarRoots(bundleID, { self.isAuthorized }) else {
                    if isAuthorized {
                        emit("dump (\(context)): \(bundleID) not running/readable")
                    }
                    continue
                }
                for (barName, bar) in roots {
                    guard isAuthorized else { return }
                    dump(element: bar, label: "\(bundleID)/\(barName)", depth: 0, context: context)
                }
            }
        }

        private func dump(element: Any, label: String, depth: Int, context: String) {
            guard depth <= 3, isAuthorized else { return }
            guard let reading = axSource.structuralAttributes(element, depth < 3, { self.isAuthorized }) else { return }
            emit(Self.formatDumpLine(
                context: context,
                depth: depth,
                label: label,
                role: reading.role,
                frame: reading.frame
            ))
            for child in reading.children {
                guard isAuthorized else { return }
                dump(element: child, label: "·", depth: depth + 1, context: context)
            }
        }

        /// Hit-tests across the main screen's menu bar strip using structural reads only, checking
        /// authorization at every AX boundary (wringer 04#1.1, RC8, Sol 7).
        private func scanStrip(context: String) {
            guard isAuthorized, let screen = axSource.screens().first else { return }
            let y = CGFloat(12)
            var lastFrame = CGRect.null
            var logged = 0

            for x in stride(from: CGFloat(0), to: screen.width, by: 15) {
                guard isAuthorized else { return }
                guard logged < 80 else {
                    emit("scan (\(context)): output cap reached")
                    break
                }
                guard let element = axSource.hitTest(CGPoint(x: x, y: y), { self.isAuthorized }) else { continue }
                guard isAuthorized else { return }
                let frame = axSource.structuralFrame(element, { self.isAuthorized }) ?? .null
                if frame == lastFrame, frame != .null { continue }
                lastFrame = frame
                guard isAuthorized else { return }
                let role = axSource.structuralRole(element, { self.isAuthorized })
                emit(Self.formatScanLine(context: context, x: x, role: role, frame: frame))
                logged += 1
            }
        }

        private static func spacerImage(width: CGFloat) -> NSImage {
            let size = NSSize(width: width, height: 16)
            let image = NSImage(size: size, flipped: false) { rect in
                NSColor.systemGray.withAlphaComponent(0.35).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
                return true
            }
            image.isTemplate = false
            return image
        }

        func performSetup(with appState: AppState) {
            self.appState = appState
            apply()
            guard Defaults.store.object(forKey: Defaults.Key.debugOverflowSpacerWidth.rawValue) != nil else { return }
            cancellable = Timer.publish(every: 1, tolerance: 0.1, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] _ in
                    self?.apply()
                }
        }

        /// Stops any pending probe and removes the active debug spacer when Accessibility is revoked (RC8).
        func handleAccessibilityRevoked() {
            probeTask?.cancel()
            probeTask = nil
            if let statusItem {
                OwnStatusBar.remove(statusItem)
                self.statusItem = nil
                emit("spacer removed: Accessibility revoked")
            }
        }

        /// Tears down the debug spacer and timer completely.
        func stop() {
            cancellable?.cancel()
            cancellable = nil
            handleAccessibilityRevoked()
        }

        func apply() {
            guard isTrusted() else {
                handleAccessibilityRevoked()
                return
            }

            let width = configuredWidthProvider()

            guard width > 0 else {
                if let statusItem {
                    OwnStatusBar.remove(statusItem)
                    self.statusItem = nil
                    emit("spacer removed")
                    scheduleProbe(context: "after removal")
                }
                return
            }

            let spacerImage = Self.spacerImage(width: width)
            let length = OwnStatusItemSpacing.padded(length: width)

            if statusItem == nil {
                let thawIconPosition: CGFloat =
                    ControlItemDefaults[.preferredPosition, ControlItem.Identifier.visible.rawValue] ?? 0
                ControlItemDefaults[.preferredPosition, Self.spacerAutosaveName] = thawIconPosition + 1
                // AppKit, the only reader of these keys, reads `.standard`, which is Defaults.store in the app (#508).
                Defaults.store.set(true, forKey: "NSStatusItem Visible \(Self.spacerAutosaveName)")
                Defaults.store.set(true, forKey: "NSStatusItem VisibleCC \(Self.spacerAutosaveName)")
                let item = OwnStatusBar.statusItem(withLength: length)
                item.autosaveName = Self.spacerAutosaveName
                item.button?.image = spacerImage
                item.button?.imageScaling = .scaleNone
                item.button?.toolTip = "Rebrab overflow spacer (debug experiment)"
                item.button?.window?.title = Self.spacerAutosaveName
                statusItem = item
                emit(
                    "spacer created, width=\(Int(width))pt, parked left of Rebrab icon (position \(Int(thawIconPosition + 1)))"
                )
            } else if statusItem?.length != length {
                statusItem?.length = length
                statusItem?.button?.image = spacerImage
                emit("spacer resized, width=\(Int(width))pt")
            } else {
                return
            }

            scheduleProbe(context: "width=\(Int(width))pt")
        }

        /// Waits for the bar to settle, then logs the spacer's own frame and structural overflow
        /// observations while Accessibility remains trusted.
        func scheduleProbe(context: String) {
            probeTask?.cancel()
            let sleep = probeSleep
            probeTask = Task { @MainActor [weak self] in
                do {
                    try await sleep(.seconds(2))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, self.isTrusted() else { return }
                self.runProbe(context: context)
            }
        }

        private func runProbe(context: String) {
            logSpacerCacheState(context: context)
            dumpMenuBarTrees(context: context)
            scanStrip(context: context)
            logOverflowObservations(context: context)
        }

        private func logSpacerCacheState(context: String) {
            if let cached = appState?.itemManager.managedItems
                .first(where: { $0.tag.title.contains("OverflowSpacer") })
            {
                let bounds = cached.bounds
                emit(
                    "probe (\(context)): spacer in item cache, bounds=(\(Int(bounds.origin.x)), \(Int(bounds.origin.y)), \(Int(bounds.width)), \(Int(bounds.height))) onScreen=\(cached.isOnScreen)"
                )
            } else if statusItem != nil {
                emit("probe (\(context)): spacer exists but is NOT in the item cache yet")
            } else {
                emit("probe (\(context)): no spacer")
            }
        }

        private func logOverflowObservations(context: String) {
            for screen in axSource.screens() {
                guard isAuthorized else { return }
                guard let bounds = axSource.structuralOverflowFrames(screen.displayID, { self.isAuthorized }) else {
                    if isAuthorized {
                        emit("probe (\(context)): display \(screen.displayID) overflow=unavailable")
                    }
                    continue
                }
                if bounds.isEmpty {
                    emit("probe (\(context)): display \(screen.displayID) overflow=absent")
                } else {
                    let described = bounds
                        .map { "(\(Int($0.origin.x)), \(Int($0.origin.y)), \(Int($0.width)), \(Int($0.height)))" }
                        .joined(separator: ", ")
                    emit("probe (\(context)): display \(screen.displayID) overflow=present at \(described)")
                }
            }
        }
    }

    extension OverflowSpacer {
        /// Standard AX roles permitted in Debug probe logs; any other string is redacted to `"other"`.
        nonisolated static let allowedAXRoles: Set<String> = [
            "AXMenuBarItem",
            "AXMenuBar",
            "AXButton",
            "AXPopUpButton",
            "AXImage",
            "AXGroup",
            "AXApplication",
        ]

        nonisolated static func sanitizedRole(_ rawRole: String?) -> String {
            guard let rawRole else { return "?" }
            return allowedAXRoles.contains(rawRole) ? rawRole : "other"
        }

        nonisolated static func formatDumpLine(
            context: String,
            depth: Int,
            label: String,
            role: String?,
            frame: CGRect?
        ) -> String {
            let frameString = frame.map {
                "(\(Int($0.origin.x)),\(Int($0.origin.y)),\(Int($0.width))x\(Int($0.height)))"
            } ?? "nil"
            let indent = String(repeating: "  ", count: depth)
            return "dump (\(context)): \(indent)\(label) role=\(sanitizedRole(role)) frame=\(frameString)"
        }

        nonisolated static func formatScanLine(
            context: String,
            x: CGFloat,
            role: String?,
            frame: CGRect
        ) -> String {
            let frameString = frame == .null
                ? "null"
                : "(\(Int(frame.origin.x)),\(Int(frame.origin.y)),\(Int(frame.width))x\(Int(frame.height)))"
            return "scan (\(context)): x=\(Int(x)) role=\(sanitizedRole(role)) frame=\(frameString)"
        }
    }
#endif
