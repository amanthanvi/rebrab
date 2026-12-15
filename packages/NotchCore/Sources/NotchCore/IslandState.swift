//
//  IslandState.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the Island shows.
public enum IslandState: String, Sendable, CaseIterable {
    /// Nothing, and the tray can't open: the bar is gone, as in full screen.
    case hidden
    /// Nothing live. The panel is ordered out; only the tracking window remains.
    case collapsed
    /// A live activity in the ears.
    case compact
    /// A banner hanging below the notch.
    case banner
    /// A live activity's preview below the notch, while the pointer rests on it (NS-SURF-018).
    case preview
    /// The tray, open.
    case expanded

    /// Whether the Island panel is on screen in this state.
    public var drawsPanel: Bool {
        self != .hidden && self != .collapsed
    }
}

/// Whether the system bar lets the Island draw.
public enum IslandVisibility: Sendable, Equatable {
    /// The bar is there: the Island draws normally.
    case shown
    /// The bar auto-hides and is out of sight: the Island draws only while the pointer is
    /// in its rects.
    case pointerGated
    /// The bar is gone, as in full screen: the Island draws nothing.
    case hidden

    /// Decides from the core's readings. Auto-hide gates the Island by the mode and the Space,
    /// not by whether the bar happens to be showing at this moment. "On Desktop Only" auto-hides
    /// only on the desktop, and a full-screen Space hides the Island anyway, so the mode alone
    /// is enough.
    /// - Parameters:
    ///   - isBarVisible: `NSScreen.isSystemMenuBarVisible()` for the Island's display.
    ///   - isAutoHideOn: Whether the bar auto-hides on this Space: the user's setting
    ///     ("Always" or "On Desktop Only") or a presentation option that auto-hides it.
    ///   - isFullscreenSpace: Whether the display shows a full-screen Space.
    public static func decide(isBarVisible: Bool, isAutoHideOn: Bool, isFullscreenSpace: Bool) -> IslandVisibility {
        if isFullscreenSpace { return .hidden }
        // An auto-hiding bar slides in and out with the pointer; its momentary visibility
        // would leave a compact Island drawn after the bar hides again.
        if isAutoHideOn { return .pointerGated }
        return isBarVisible ? .shown : .hidden
    }
}

/// The facts the Island's state is derived from.
public struct IslandFacts: Sendable, Equatable {
    public var visibility: IslandVisibility
    public var isTrayOpen: Bool
    public var pointerInside: Bool
    public var hasCompactActivity: Bool
    public var hasBanner: Bool
    public var isPreviewing: Bool

    public init(
        visibility: IslandVisibility,
        isTrayOpen: Bool = false,
        pointerInside: Bool = false,
        hasCompactActivity: Bool = false,
        hasBanner: Bool = false,
        isPreviewing: Bool = false
    ) {
        self.visibility = visibility
        self.isTrayOpen = isTrayOpen
        self.pointerInside = pointerInside
        self.hasCompactActivity = hasCompactActivity
        self.hasBanner = hasBanner
        self.isPreviewing = isPreviewing
    }

    /// The state these facts call for.
    public var state: IslandState {
        switch visibility {
        case .hidden:
            return .hidden
        case .pointerGated where !pointerInside && !isTrayOpen:
            return .hidden
        case .shown, .pointerGated:
            if isTrayOpen { return .expanded }
            // A preview shows only with the bar shown, as a banner would, never over an
            // auto-hidden bar, and only for a live activity.
            if isPreviewing, visibility == .shown, hasCompactActivity { return .preview }
            if hasBanner { return .banner }
            if hasCompactActivity { return .compact }
            return .collapsed
        }
    }
}

/// When the tray opens and closes: hover with an optional delay, a click that toggles,
/// a drag over the notch, and the auto-hide delay after the pointer leaves. Pure; the
/// owner runs one timer for `deadline`. Time is the continuous clock's, the one `Task.sleep`
/// keeps, so the timer and the deadline it was armed for can never disagree.
public struct TrayMachine: Sendable, Equatable {
    public struct Settings: Sendable, Equatable {
        public var opensOnHover: Bool
        /// How long the pointer rests on the notch before the tray opens. A short rest
        /// keeps a pointer passing over the notch from opening it.
        public var hoverDelay: TimeInterval
        public var opensOnClick: Bool
        public var autoHideDelay: TimeInterval
        /// Whether resting on a live activity shows its preview first (NS-SURF-018).
        public var previewsOnHover: Bool

        public init(
            opensOnHover: Bool = true,
            hoverDelay: TimeInterval = 0.3,
            opensOnClick: Bool = true,
            autoHideDelay: TimeInterval = 0.4,
            previewsOnHover: Bool = false
        ) {
            self.opensOnHover = opensOnHover
            self.hoverDelay = max(0, hoverDelay)
            self.opensOnClick = opensOnClick
            self.autoHideDelay = max(0, autoHideDelay)
            self.previewsOnHover = previewsOnHover
        }

        /// With a preview, the tray opens on hover only after this long from entering at the
        /// least, so the preview has time to be read (NS-SURF-018).
        public static let previewOpenDelay: TimeInterval = 0.6

        /// How long after entering a previewed hover opens the tray.
        public var previewedOpenDelay: TimeInterval {
            max(hoverDelay, Self.previewOpenDelay)
        }
    }

    public enum Phase: Sendable, Equatable {
        case closed
        case opening(at: ContinuousClock.Instant)
        case open
        case closing(at: ContinuousClock.Instant)
        /// The pointer rests on a live activity: its preview shows `at`, and with hover-to-open
        /// on, the tray opens `opensAt`.
        case previewPending(at: ContinuousClock.Instant, opensAt: ContinuousClock.Instant?)
        /// The preview shows; the tray opens `opensAt`, on a click, or not at all.
        case previewing(opensAt: ContinuousClock.Instant?)
    }

    public enum Event: Sendable, Equatable {
        case pointerEntered
        case pointerExited
        /// Opens a closed tray when click-to-open is on, and closes an open one. A tray a click
        /// opens is open on purpose, as with `requestOpen`: the pointer leaving the place it
        /// clicked doesn't close it, and only its leaving after it next comes back does.
        case clicked
        /// The owner's timer reached `deadline`.
        case timerFired
        /// Something else took the screen, such as Quick Search, or the Island hid.
        case forceClose
        /// Open on purpose, from the keyboard, a menu, Quick Search or the accessibility button,
        /// whatever the hover and click settings say. Such a tray stays open until it is closed
        /// on purpose; the pointer leaving closes it only once the pointer has been inside.
        case requestOpen
        /// Open on purpose from a shortcut or Rebrab's menu, for `seconds` unless the pointer
        /// comes in (NS-SURF-027): with the pointer still elsewhere at the end, the tray closes.
        /// Once the pointer has been inside, it closes as a hovered tray does.
        case requestOpenBriefly(seconds: TimeInterval)
        /// A drag of files or URLs came over the notch. The tray opens and stays open
        /// until the drag leaves, so the user can drop on a page.
        case dragEntered
        /// The drag left or ended. The tray then closes as if the pointer had left.
        case dragExited
        /// Shows the preview with no pointer, for Debug's `-RebrabNotchPreviewOnStart`. It ends
        /// as a hovered preview does, or on `forceClose`.
        case requestPreview

        /// Whether the event opens the tray on purpose: it takes the keyboard as it opens.
        public var opensOnPurpose: Bool {
            switch self {
            case .requestOpen, .requestOpenBriefly: true
            default: false
            }
        }
    }

    public private(set) var phase = Phase.closed
    /// Whether a drag is over the notch, which holds the tray open.
    public private(set) var isDragging = false
    /// Whether the tray was opened on purpose and the pointer hasn't come inside since, which
    /// holds it open: a pointer that never arrived can't leave. A click sets it too: the
    /// pointer that clicked is already inside, and its first leaving is the user moving on.
    public private(set) var awaitsPointer = false
    public var settings: Settings
    /// Whether there is something to preview now: a live activity on a surface where a preview
    /// may show. The owner keeps it current; while false, resting opens as it always did.
    public var canPreview = false

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    public var isOpen: Bool {
        switch phase {
        case .open, .closing: true
        case .closed, .opening, .previewPending, .previewing: false
        }
    }

    /// Whether a preview shows.
    public var isPreviewing: Bool {
        if case .previewing = phase { return true }
        return false
    }

    /// When the owner's one timer should fire, if any.
    public var deadline: ContinuousClock.Instant? {
        switch phase {
        case let .opening(at), let .closing(at), let .previewPending(at, _): at
        case let .previewing(opensAt): opensAt
        case .closed, .open: nil
        }
    }

    public mutating func handle(_ event: Event, now: ContinuousClock.Instant) {
        // A closing tray whose deadline has passed closes, whatever holds it open, so the
        // owner's timer can never be left with a deadline in the past to fire at again.
        if event == .timerFired, case let .closing(at) = phase, at <= now {
            isDragging = false
            awaitsPointer = false
            phase = .closed
            return
        }
        switch event {
        case .forceClose:
            isDragging = false
            awaitsPointer = false
            phase = .closed
        case .requestOpen, .requestOpenBriefly, .requestPreview:
            request(event, now: now)
        case .dragEntered:
            isDragging = true
            phase = .open
        case .dragExited where awaitsPointer && isOpen:
            // A drag passing over a tray opened on purpose leaves it as it found it.
            isDragging = false
            phase = .open
        case .dragExited:
            isDragging = false
            handlePointer(.pointerExited, now: now)
        case .pointerEntered where awaitsPointer:
            awaitsPointer = false
            handlePointer(event, now: now)
        case .pointerExited where awaitsPointer && isOpen, .timerFired where awaitsPointer && isOpen:
            // Opened on purpose with the pointer elsewhere: its leaving means nothing yet.
            break
        case .pointerExited where isDragging, .timerFired where isDragging && isOpen:
            // The pointer leaving the notch's rects mid-drag must not close the tray the
            // drag is aiming for.
            break
        case .pointerEntered, .pointerExited, .clicked, .timerFired:
            handlePointer(event, now: now)
        }
    }

    /// A request made on purpose: to open, or to show the preview with no pointer.
    private mutating func request(_ event: Event, now: ContinuousClock.Instant) {
        if event == .requestPreview {
            if canPreview, !isOpen {
                phase = .previewing(opensAt: nil)
            }
        } else {
            openOnPurpose(event, now: now)
        }
    }

    /// Opens on purpose: until closed, or briefly, scheduled to close but open, so the pointer
    /// coming in keeps it open.
    private mutating func openOnPurpose(_ event: Event, now: ContinuousClock.Instant) {
        awaitsPointer = true
        if case let .requestOpenBriefly(seconds) = event, seconds > 0, seconds.isFinite {
            phase = .closing(at: now.advanced(by: .seconds(seconds)))
        } else {
            phase = .open
        }
    }

    private mutating func handlePointer(_ event: Event, now: ContinuousClock.Instant) {
        switch phase {
        case .closed:
            handleClosed(event, now: now)
        case let .opening(at):
            handleOpening(event, at: at, now: now)
        case .open:
            if event == .clicked {
                awaitsPointer = false
                phase = .closed
            } else if event == .pointerExited {
                phase = settings.autoHideDelay > 0 ? .closing(at: now.advanced(by: .seconds(settings.autoHideDelay))) : .closed
            }
        case let .closing(at):
            if event == .clicked || event == .timerFired && at <= now {
                phase = .closed
            } else if event == .pointerEntered {
                phase = .open
            }
        case .previewPending, .previewing:
            handlePreview(event, now: now)
        }
    }

    /// Opening on hover: the pointer leaving cancels it; its time or a click opens the tray.
    private mutating func handleOpening(_ event: Event, at: ContinuousClock.Instant, now: ContinuousClock.Instant) {
        if event == .pointerExited {
            phase = .closed
        } else if event == .clicked && settings.opensOnClick || event == .timerFired && at <= now {
            phase = .open
            // A click opens it on purpose (see `openOnClick`); the rest of the hover doesn't.
            awaitsPointer = event == .clicked
        }
    }

    /// A preview, pending or shown: the pointer leaving ends it, a click opens the tray, and
    /// with hover-to-open on, the tray opens at its time.
    private mutating func handlePreview(_ event: Event, now: ContinuousClock.Instant) {
        let opensAt: ContinuousClock.Instant? = switch phase {
        case let .previewPending(_, opensAt), let .previewing(opensAt): opensAt
        default: nil
        }
        switch event {
        case .pointerExited:
            phase = .closed
        case .clicked where settings.opensOnClick:
            openOnClick()
        case .timerFired:
            if let opensAt, opensAt <= now {
                phase = .open
            } else if case let .previewPending(at, _) = phase, at <= now {
                phase = .previewing(opensAt: opensAt)
            }
        default:
            break
        }
    }

    /// A click opens the tray on purpose: the pointer that clicked is inside, and its first
    /// leaving is the user moving on, which doesn't close the tray.
    private mutating func openOnClick() {
        phase = .open
        awaitsPointer = true
    }

    private mutating func handleClosed(_ event: Event, now: ContinuousClock.Instant) {
        switch event {
        case .pointerEntered where settings.previewsOnHover && canPreview:
            let opensAt = settings.opensOnHover ? now.advanced(by: .seconds(settings.previewedOpenDelay)) : nil
            phase = settings.hoverDelay > 0
                ? .previewPending(at: now.advanced(by: .seconds(settings.hoverDelay)), opensAt: opensAt)
                : .previewing(opensAt: opensAt)
        case .pointerEntered where settings.opensOnHover:
            phase = settings.hoverDelay > 0 ? .opening(at: now.advanced(by: .seconds(settings.hoverDelay))) : .open
        case .clicked where settings.opensOnClick:
            openOnClick()
        default:
            break
        }
    }
}
