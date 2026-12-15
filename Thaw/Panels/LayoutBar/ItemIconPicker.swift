//
//  ItemIconPicker.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI
import ThawUI
import UniformTypeIdentifiers

/// A window listing every small image an item's app ships, so the user picks
/// the one Thaw draws for the item when it has no capture. Works the same for
/// every app; an app that ships nothing still offers "Choose Image…".
@MainActor
enum ItemIconPicker {
    private static var window: NSWindow?
    static let tasks = Tasks()

    static func present(for item: MenuBarItem, appState: AppState, presentationID: UUID? = nil) {
        let bundleURL = item.sourcePID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL }
        let view = ItemIconPickerView(
            item: item,
            candidates: BundledStatusIcon.candidates(forBundleAt: bundleURL),
            onDone: { window?.close() }
        )
        .environment(appState)

        let panel = window ?? makeWindow()
        panel.title = title(for: item, appState: appState)
        panel.contentViewController = NSHostingController(rootView: view)
        panel.setContentSize(NSSize(width: 460, height: 420))
        panel.center()
        window = panel
        appState.activate(withPolicy: appState.userWindowActivationPolicy)
        panel.makeKeyAndOrderFront(nil)
        tasks.screening = closeWhenScreened(item.uniqueIdentifier, for: presentationID, gate: appState.menuBarManager.revealGate) { window?.close() }
        tasks.naming = retitle(item, appState: appState) { window?.title = $0 }
    }

    /// The picker's title. A folder icon is named from its group by the lock now, never the saved label (02#2).
    static func title(for item: MenuBarItem, appState: AppState) -> String {
        let name = GroupFolders.shownName(of: item, appState: appState) ?? MenuBarItemDisplayName.displayName(for: item)
        return String(localized: "Icon for \(name)")
    }

    /// Sets the title again whenever it changes (a relock renames a folder icon, which stays unscreened), until cancelled.
    static func retitle(_ item: MenuBarItem, appState: AppState, set: @escaping @MainActor (String) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            for await text in Observations({ title(for: item, appState: appState) }) {
                set(text)
            }
        }
    }

    /// Runs close once the item is behind a lock for the host that opened the picker (a relock, or a move behind a lock),
    /// and ends there.
    static func closeWhenScreened(
        _ itemID: String,
        for id: UUID?,
        gate: RevealGate,
        close: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            for await screened in Observations({ gate.isScreened(itemID, for: id) }) where screened {
                close()
                return
            }
        }
    }

    /// The picker's window, never ordered in here, with its close ending `tasks`.
    static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 280)
        tasks.end(whenClosing: window)
        return window
    }

    /// What follows the item while the picker is up. A new item's replaces the last, and closing the picker (Done, its
    /// close button or a relock) ends both.
    final class Tasks {
        /// Follows the reveal lock: the title names the item (MB-SEC-056, 06#1).
        var screening: Task<Void, Never>? {
            didSet { oldValue?.cancel() }
        }

        /// Keeps the title on the name shown now: a folder icon's follows its group and the lock (02#2).
        var naming: Task<Void, Never>? {
            didSet { oldValue?.cancel() }
        }

        private var closing: (any NSObjectProtocol)?

        func end(whenClosing window: NSWindow, center: NotificationCenter = .default) {
            closing = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screening = nil
                    self?.naming = nil
                }
            }
        }
    }
}

/// Internal rather than private so tests can render the picker without opening its window.
struct ItemIconPickerView: View {
    let item: MenuBarItem
    let candidates: [BundledStatusIcon.Candidate]
    let onDone: () -> Void

    @State private var isImporting = false
    @State private var importError: LocalizedErrorWrapper?
    /// Optional, since the picker is also hosted without the app, in tests.
    @Environment(AppState.self) private var appState: AppState?

    private let columns = [GridItem(.adaptive(minimum: 56, maximum: 72), spacing: ThawSpacing.base)]

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.inset) {
            Text("Shown in place of \(Constants.displayName)'s picture of the item.")
                .font(ThawType.detail)
                .foregroundStyle(ThawInk.supporting)
                .fixedSize(horizontal: false, vertical: true)

            if candidates.isEmpty {
                ThawEmptyState(
                    systemImage: "photo.on.rectangle",
                    title: "No icons found in this app",
                    caption: "Choose an image file instead."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: ThawSpacing.base) {
                        ForEach(candidates) { candidate in
                            Button {
                                choose(candidate.image)
                            } label: {
                                tile(candidate.image)
                            }
                            .buttonStyle(.plain)
                            .help(candidate.name)
                            .accessibilityLabel(candidate.name)
                        }
                    }
                    .padding(ThawSpacing.tight)
                }
            }

            HStack(spacing: ThawSpacing.base) {
                Button("Automatic") {
                    choose(nil)
                }
                .buttonStyle(.settingsGlass)
                .disabled(!MenuBarItemIconChoices.shared.hasChoice(for: item))
                .help("Use the app's own menu bar icon when \(Constants.displayName) finds one, and the app icon otherwise")
                Button("Choose Image…") {
                    isImporting = true
                }
                .buttonStyle(.settingsGlass)
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(.thawProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(ThawSpacing.gutter)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image]) { result in
            do {
                guard let image = try NSImage(data: result.get().contentsOfPickedFile()) else { return }
                image.size = Self.menuBarSize(for: image.size)
                choose(image)
            } catch {
                importError = LocalizedErrorWrapper(error)
            }
        }
        .errorAlert($importError)
    }

    private func tile(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .renderingMode(image.isTemplate ? .template : .original)
            .resizable()
            .scaledToFit()
            .frame(width: 22, height: 22)
            .frame(width: 56, height: 44)
            .background(.quinary, in: RoundedRectangle(cornerRadius: ThawRadius.control / 2, style: .continuous))
            .contentShape(Rectangle())
    }

    private func choose(_ image: NSImage?) {
        LayoutEditUndo.setIcon(image, for: item, undoManager: appState?.layoutUndo)
    }

    /// A picked file is drawn at menu bar height whatever its pixel size.
    static func menuBarSize(for size: CGSize) -> CGSize {
        MenuBarItemIconChoices.glyphSize(for: size)
    }
}
