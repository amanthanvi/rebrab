//
//  NowPlayingVisualizer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import QuartzCore
import SwiftUI

/// The animated visualizer's style (NS-MEDIA-007). It moves
/// with whether the track plays, never with the sound: it reads no audio and asks for nothing.
public enum NowPlayingVisualizerStyle: String, CaseIterable, Sendable {
    case off
    case bars
    case wave
}

/// What the right ear shows while the visualizer is on.
public enum NowPlayingEarContent: String, CaseIterable, Sendable {
    case artwork
    case visualizer
}

/// When the visualizer moves. Pure, so every condition is tested.
enum NowPlayingVisualizerMotion {
    struct Conditions: Equatable {
        var style: NowPlayingVisualizerStyle
        var playing: Bool
        /// The view is in a window that is on screen and not covered.
        var onScreen: Bool
        var reduceMotion: Bool
        var lowPower: Bool
        var screenLocked: Bool
    }

    /// It moves only while every condition holds; otherwise it draws still.
    static func moves(_ conditions: Conditions) -> Bool {
        conditions.style != .off && conditions.playing && conditions.onScreen && !conditions.reduceMotion
            && !conditions.lowPower && !conditions.screenLocked
    }

    /// The shared clock. Every bar and the wave step together, `stepsPerSecond` times a second, in discrete
    /// keyframes, so the render server redraws the ear only on a step. Smooth animations redrew it at the
    /// display's rate (up to 120 Hz) for +32 pt of WindowServer CPU, and at about 12 Hz for +2.65 pt; discrete
    /// steps at 8 Hz cost +2.06 pt. The cost scales with the rate, so it steps at 6 Hz.
    static let stepsPerSecond: Double = 6
    /// Steps before the pattern repeats: 3 s at 6 a second.
    static let stepsPerCycle = 18
    static var cycleDuration: CFTimeInterval {
        Double(stepsPerCycle) / stepsPerSecond
    }

    /// The render server's frame rate while it moves: no faster than the steps.
    static let frameRate = CAFrameRateRange(minimum: 3, maximum: 6, preferred: 6)
    /// A bar's height range, as a fraction of the view's height; still, it sits at `stillScale`.
    static let barScales: ClosedRange<CGFloat> = 0.25 ... 1
    static let stillScale: CGFloat = 0.5

    /// Each bar's heights over one cycle: fixed, within `barScales`, and different for every bar.
    static let barHeights: [[CGFloat]] = (0 ..< 4).map { bar in
        (0 ..< stepsPerCycle).map { step in
            let phase = Double(step) * (0.55 + 0.21 * Double(bar)) + Double(bar) * 1.3
            return barScales.lowerBound + (barScales.upperBound - barScales.lowerBound) * CGFloat(abs(sin(phase)))
        }
    }

    /// The wave's amplitude at each step of a cycle, from -1 to 1.
    static let waveAmplitudes: [CGFloat] = (0 ..< stepsPerCycle).map { step in
        CGFloat(sin(2 * Double.pi * Double(step) / Double(stepsPerCycle)))
    }

    /// One discrete keyframe animation on the shared clock.
    static func steps(_ keyPath: String, values: [Any]) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        // Discrete keyframes take one more key time than values: each value holds until the next.
        animation.keyTimes = (0 ... values.count).map { NSNumber(value: Double($0) / Double(values.count)) }
        animation.calculationMode = .discrete
        animation.duration = cycleDuration
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = frameRate
        return animation
    }
}

/// The visualizer, for SwiftUI: decorative, so VoiceOver skips it.
struct NowPlayingVisualizer: View {
    let style: NowPlayingVisualizerStyle
    let playing: Bool
    var color: Color = .white

    var body: some View {
        NowPlayingVisualizerLayers(style: style, playing: playing, color: NSColor(color))
            .accessibilityHidden(true)
    }
}

/// Hosts the layer-backed view.
struct NowPlayingVisualizerLayers: NSViewRepresentable {
    let style: NowPlayingVisualizerStyle
    let playing: Bool
    let color: NSColor

    func makeNSView(context _: Context) -> NowPlayingVisualizerView {
        NowPlayingVisualizerView()
    }

    func updateNSView(_ view: NowPlayingVisualizerView, context _: Context) {
        view.update(style: style, playing: playing, color: color)
    }
}

/// Draws the visualizer with Core Animation. Its animations repeat and autoreverse in the render
/// server once committed, so moving costs Rebrab no work per frame: no timer, `TimelineView` or
/// display link. The view works only when the motion rule's inputs change.
@MainActor
final class NowPlayingVisualizerView: NSView {
    /// What the system says now; tests give their own.
    struct System {
        var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        var increaseContrast: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
        var lowPower: () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    }

    var system = System() {
        didSet { refresh() }
    }

    /// Whether the view is on screen; tests set it, the app reads the window.
    var onScreenOverride: Bool? {
        didSet { refresh() }
    }

    private(set) var style: NowPlayingVisualizerStyle = .off
    private(set) var playing = false
    private var color = NSColor.white
    private var screenLocked = false
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    let bars: [CALayer] = (0 ..< 4).map { _ in CALayer() }
    let wave = CAShapeLayer()
    static let animationKey = "rebrab.visualizer"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for bar in bars {
            bar.cornerRadius = 1
            layer?.addSublayer(bar)
        }
        wave.fillColor = nil
        wave.lineWidth = 1.5
        wave.lineCap = .round
        layer?.addSublayer(wave)
        observeSystem()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    isolated deinit {
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
        }
    }

    func update(style: NowPlayingVisualizerStyle, playing: Bool, color: NSColor) {
        self.style = style
        self.playing = playing
        self.color = color
        refresh()
    }

    var conditions: NowPlayingVisualizerMotion.Conditions {
        NowPlayingVisualizerMotion.Conditions(
            style: style,
            playing: playing,
            onScreen: onScreenOverride ?? isOnScreen,
            reduceMotion: system.reduceMotion(),
            lowPower: system.lowPower(),
            screenLocked: screenLocked
        )
    }

    /// Whether any layer carries the visualizer's animation now.
    var isMoving: Bool {
        (bars + [wave]).contains { $0.animation(forKey: Self.animationKey) != nil }
    }

    private var isOnScreen: Bool {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return false }
        return window.occlusionState.contains(.visible)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindow()
        refresh()
    }

    override func layout() {
        super.layout()
        placeLayers()
    }

    // MARK: Drawing

    private func refresh() {
        let solid = system.increaseContrast() ? NSColor.white : color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars {
            bar.backgroundColor = solid.cgColor
            bar.isHidden = style != .bars
        }
        wave.strokeColor = solid.cgColor
        wave.isHidden = style != .wave
        CATransaction.commit()
        let moves = NowPlayingVisualizerMotion.moves(conditions)
        if moves, !isMoving {
            startMoving()
        } else if !moves, isMoving {
            stopMoving()
        }
    }

    private func placeLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = bounds.width / CGFloat(bars.count * 2 - 1)
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: width * (CGFloat(index) * 2 + 0.5), y: bounds.midY)
            if bar.animation(forKey: Self.animationKey) == nil {
                bar.transform = CATransform3DMakeScale(1, NowPlayingVisualizerMotion.stillScale, 1)
            }
        }
        wave.frame = bounds
        wave.path = Self.wavePath(in: bounds, amplitude: 0)
        CATransaction.commit()
    }

    private func startMoving() {
        // One transaction, so every layer starts on the same beat of the shared clock.
        CATransaction.begin()
        if style == .bars {
            for (index, bar) in bars.enumerated() {
                let heights = NowPlayingVisualizerMotion.barHeights[index].map { NSNumber(value: Double($0)) }
                bar.add(NowPlayingVisualizerMotion.steps("transform.scale.y", values: heights), forKey: Self.animationKey)
            }
        } else if style == .wave {
            let paths = NowPlayingVisualizerMotion.waveAmplitudes.map { Self.wavePath(in: bounds, amplitude: $0) }
            wave.add(NowPlayingVisualizerMotion.steps("path", values: paths), forKey: Self.animationKey)
        }
        CATransaction.commit()
    }

    /// Settles each layer at its still shape over a moment rather than freezing mid-stroke.
    private func stopMoving() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        for bar in bars + [wave] {
            if let shown = bar.presentation() {
                bar.transform = shown.transform
            }
            bar.removeAnimation(forKey: Self.animationKey)
        }
        for bar in bars {
            bar.transform = CATransform3DMakeScale(1, NowPlayingVisualizerMotion.stillScale, 1)
        }
        wave.path = Self.wavePath(in: bounds, amplitude: 0)
        CATransaction.commit()
    }

    /// One period of a sine across the view, scaled by `amplitude` (0 is a flat line).
    static func wavePath(in rect: CGRect, amplitude: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let steps = 24
        for step in 0 ... steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(
                x: rect.minX + rect.width * fraction,
                y: rect.midY + sin(fraction * 2 * .pi) * rect.height * 0.4 * amplitude
            )
            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }

    // MARK: Following the system

    private func observeSystem() {
        let workspace = NSWorkspace.shared.notificationCenter
        let local = NotificationCenter.default
        let distributed = DistributedNotificationCenter.default()
        observers += [
            (workspace, workspace.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }),
            (local, local.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }),
            (distributed, distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setLocked(true) }
            }),
            (distributed, distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setLocked(false) }
            }),
        ]
    }

    private var windowObserver: (any NSObjectProtocol)?

    private func observeWindow() {
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
        }
        windowObserver = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    private func setLocked(_ locked: Bool) {
        screenLocked = locked
        refresh()
    }
}

/// The visualizer beside a title, in the tray and the preview, whenever it's on.
struct NowPlayingVisualizerBadge: View {
    let controller: NowPlayingController
    var color: Color = .white

    var body: some View {
        if controller.visualizerStyle != .off {
            NowPlayingVisualizer(style: controller.visualizerStyle, playing: controller.isPlaying, color: color)
                .frame(width: 18, height: 12)
        }
    }
}

/// The visualizer's settings, under Now Playing's switch.
struct NowPlayingVisualizerSettings: View {
    let controller: NowPlayingController
    let saveChoice: (_ choice: NowPlayingChoice, _ value: String) -> Void

    var body: some View {
        Picker("Visualizer", selection: Binding(
            get: { controller.visualizerStyle },
            set: {
                controller.visualizerStyle = $0
                saveChoice(.visualizerStyle, $0.rawValue)
            }
        )) {
            Text("Off").tag(NowPlayingVisualizerStyle.off)
            Text("Bars").tag(NowPlayingVisualizerStyle.bars)
            Text("Wave").tag(NowPlayingVisualizerStyle.wave)
        }
        Text("Bars that move while something plays, from whether it plays, not from the sound. It uses more energy while music plays and the notch shows it.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Picker("In the ear", selection: Binding(
            get: { controller.earContent },
            set: {
                controller.earContent = $0
                saveChoice(.earContent, $0.rawValue)
            }
        )) {
            Text("Artwork").tag(NowPlayingEarContent.artwork)
            Text("Visualizer").tag(NowPlayingEarContent.visualizer)
        }
        .disabled(controller.visualizerStyle == .off)
        .padding(.leading, 12)
    }
}

extension NowPlayingController {
    /// Whether the ear draws the visualizer instead of the artwork: only while it's on and chosen.
    public var showsVisualizerInEar: Bool {
        visualizerStyle != .off && earContent == .visualizer
    }
}
