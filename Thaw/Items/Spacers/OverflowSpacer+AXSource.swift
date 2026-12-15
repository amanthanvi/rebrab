//
//  OverflowSpacer+AXSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#if DEBUG
    import Cocoa
    import MenuBarModel
    import ThawAXCore

    /// Structural-only AX node reading for `OverflowSpacer`: never requests `AXTitle`, `AXDescription`,
    /// `AXIdentifier`, `AXHelp`, or `AXValue` (wringer 04#1.1, Sol 7).
    struct OverflowSpacerStructuralReading {
        var role: String?
        var frame: CGRect?
        var children: [Any]
    }

    /// Injectable structural-only AX source for `OverflowSpacer` with per-call authorization boundaries (Sol 7).
    @MainActor
    struct OverflowSpacerAXSource {
        var menuBarRoots: (String, () -> Bool) -> [(barName: String, element: Any)]?
        var structuralAttributes: (Any, Bool, () -> Bool) -> OverflowSpacerStructuralReading?
        var hitTest: (CGPoint, () -> Bool) -> Any?
        var structuralFrame: (Any, () -> Bool) -> CGRect?
        var structuralRole: (Any, () -> Bool) -> String?
        var structuralOverflowFrames: (CGDirectDisplayID, () -> Bool) -> [CGRect]?
        var screens: () -> [(displayID: CGDirectDisplayID, width: CGFloat)]

        static let live = Self(
            menuBarRoots: { bundleID, isAuthorized in
                guard isAuthorized(),
                      let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
                      let app = AXHelpers.application(for: runningApp)
                else { return nil }
                var roots: [(String, Any)] = []
                if isAuthorized(), let extras = AXHelpers.extrasMenuBar(for: app) { roots.append(("extras", extras)) }
                if isAuthorized(), let menuBar = AXHelpers.menuBar(for: app) { roots.append(("menuBar", menuBar)) }
                return roots
            },
            structuralAttributes: { element, includingChildren, isAuthorized in
                guard let axElement = element as? AXElement,
                      let attrs = AXHelpers.structuralAttributes(
                          includingChildren: includingChildren,
                          isAuthorized: isAuthorized,
                          readValues: axElement.values,
                          readChildren: { AXHelpers.children(for: axElement) }
                      )
                else { return nil }
                return OverflowSpacerStructuralReading(role: attrs.role, frame: attrs.frame, children: attrs.children)
            },
            hitTest: { point, isAuthorized in
                guard isAuthorized() else { return nil }
                return AXHelpers.element(at: point)
            },
            structuralFrame: { element, isAuthorized in
                guard isAuthorized(), let axElement = element as? AXElement else { return nil }
                return AXHelpers.frame(for: axElement)
            },
            structuralRole: { element, isAuthorized in
                guard isAuthorized(), let axElement = element as? AXElement else { return nil }
                return AXHelpers.roleString(for: axElement)
            },
            structuralOverflowFrames: { displayID, isAuthorized in
                Self.liveStructuralOverflowFrames(on: displayID, isAuthorized: isAuthorized)
            },
            screens: {
                NSScreen.screens.map { ($0.displayID, $0.frame.width) }
            }
        )

        /// Reads overflow chevron frames using only structural attributes (`AXChildren`, `AXOverflowButton`,
        /// `AXRole`, `AXFrame`) with an authorization check at every AX boundary (Sol 7).
        private static func liveStructuralOverflowFrames(
            on displayID: CGDirectDisplayID,
            isAuthorized: () -> Bool
        ) -> [CGRect]? {
            guard isAuthorized(),
                  let agent = NSRunningApplication.runningApplications(
                      withBundleIdentifier: SharedConstants.menuBarHostingBundleID
                  ).first,
                  let app = AXHelpers.application(for: agent),
                  isAuthorized(),
                  let bar = AXHelpers.extrasMenuBar(for: app),
                  isAuthorized(),
                  let children = AXHelpers.childrenIfAvailable(for: bar)
            else { return nil }

            let displayBounds = CGDisplayBounds(displayID)
            var controls: [AXElement] = []
            for element in [bar] + children {
                guard isAuthorized() else { return nil }
                if let button = AXHelpers.overflowButton(for: element) {
                    controls.append(button)
                }
            }
            for child in children {
                guard isAuthorized() else { return nil }
                if AXPrimitives.isMenuBarAgentOverflowRole(AXHelpers.roleString(for: child)) {
                    controls.append(child)
                }
            }
            var seen = Set<CGRect>()
            var frames: [CGRect] = []
            for control in controls {
                guard isAuthorized() else { return nil }
                if let frame = AXHelpers.frame(for: control),
                   !frame.isNull,
                   !frame.isEmpty,
                   displayBounds.contains(frame.center),
                   seen.insert(frame).inserted
                {
                    frames.append(frame)
                }
            }
            return frames
        }
    }
#endif
