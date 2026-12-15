//
//  MenuBarMaterialViews.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import Combine

enum MenuBarMaterialSurface {
    /// Sends when macOS's display accessibility options change, such as Reduce Transparency, so a
    /// surface drawn at an opacity is drawn again at once rather than at the next appearance edit.
    static var displayOptionsChanges: AnyPublisher<Void, Never> {
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    /// A blur of what is behind the overlay. The overlay never becomes key, so the blur must not
    /// follow window activity or it would go flat.
    static func makeVisualEffectView() -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        view.blendingMode = .behindWindow
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    /// Frosts at thickness: its material, drawn at its opacity, or opaque under Reduce Transparency.
    static func apply(
        _ thickness: MenuBarMaterialThickness,
        to view: NSVisualEffectView,
        reducingTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    ) {
        view.material = thickness.visualEffectMaterial
        view.alphaValue = thickness.effectOpacity(reducingTransparency: reducingTransparency)
    }
}

extension NSView {
    /// Pins this view's edges to another view's, with the bottom edge raised by bottomInset.
    func pinEdges(to parent: NSView, bottomInset: CGFloat = 0) {
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: parent.topAnchor),
            leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -bottomInset),
        ])
    }
}

/// The shape fill's Material: a blur masked to the shape, with the shape's border drawn above it,
/// since the bar's own drawing sits beneath the blur.
final class MenuBarTintMaterialView: NSView {
    private let blur = MenuBarMaterialSurface.makeVisualEffectView()
    private let maskLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        addSubview(blur)
        blur.pinEdges(to: self)
        blur.wantsLayer = true
        maskLayer.fillRule = .evenOdd
        blur.layer?.mask = maskLayer
        borderLayer.fillColor = nil
        borderLayer.zPosition = 1
        layer?.addSublayer(borderLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Frosts the area inside path at the given thickness, and strokes the path with border.
    func update(path: CGPath, thickness: MenuBarMaterialThickness, border: MenuBarLiquidGlassContainerView.Border) {
        MenuBarMaterialSurface.apply(thickness, to: blur)
        maskLayer.frame = bounds
        maskLayer.path = path
        borderLayer.frame = bounds
        borderLayer.path = path
        borderLayer.strokeColor = border.color
        borderLayer.lineWidth = border.width * 2
        borderLayer.lineDashPattern = border.style.dashPattern(width: border.width)?.map { NSNumber(value: Double($0)) }
        borderLayer.isHidden = border.color == nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
