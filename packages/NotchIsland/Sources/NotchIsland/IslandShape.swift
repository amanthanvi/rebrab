//
//  IslandShape.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI

/// The Island's silhouette: a body hanging from the top of the screen, with concave shoulders
/// where it leaves the bar and rounded bottom corners, like the notch itself.
///
/// Open, the body has a neck: inside the menu bar's band it is only as wide as the notch and its
/// ears, so the app menus and status items beside it stay uncovered and clickable, and it widens
/// into the tray only below the bar. `neckLeft` and `neckRight` are how far the neck's edges sit
/// inside the body's on each side; both 0 means no neck.
///
/// The rect includes the shoulders, so the body proper is inset by `shoulderRadius` on each side.
/// Coordinates are SwiftUI's, y down, with the top edge on the screen's top.
struct IslandShape: Shape {
    var neckLeft: CGFloat = 0
    var neckRight: CGFloat = 0
    var neckHeight: CGFloat = 0
    /// The Floating Capsule while idle or compact: a pill inside the bar, not hanging from it.
    var isPill = false
    var shoulderRadius: CGFloat
    var bottomRadius: CGFloat

    /// How round the corners where the neck meets the tray are.
    private static let filletRadius: CGFloat = 10

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(neckLeft, neckRight), AnimatablePair(neckHeight, bottomRadius)) }
        set {
            neckLeft = newValue.first.first
            neckRight = newValue.first.second
            neckHeight = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        if isPill {
            return Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .continuous)
        }
        var path = Path()
        let shoulder = min(max(shoulderRadius, 0), rect.width / 4, rect.height / 2)
        guard rect.width > 2 * shoulder, rect.height > 0.5 else { return path }
        let trayLeft = rect.minX + shoulder
        let trayRight = rect.maxX - shoulder
        let left = max(0, neckLeft)
        let right = max(0, neckRight)
        let neckLeftX = min(trayLeft + left, trayRight)
        let neckRightX = max(trayRight - right, neckLeftX)
        let neckBottom = rect.minY + min(max(neckHeight, shoulder), rect.height)
        let trayHeight = rect.maxY - neckBottom
        let bottom = min(max(bottomRadius, 0), (trayRight - trayLeft) / 2, max(0, rect.height - shoulder))
        let filletLeft = min(Self.filletRadius, left / 2, trayHeight / 2, neckBottom - rect.minY - shoulder)
        let filletRight = min(Self.filletRadius, right / 2, trayHeight / 2, neckBottom - rect.minY - shoulder)

        path.move(to: CGPoint(x: neckLeftX - shoulder, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: neckLeftX, y: rect.minY + shoulder), control: CGPoint(x: neckLeftX, y: rect.minY))
        if left > 0.5, filletLeft > 0 {
            path.addLine(to: CGPoint(x: neckLeftX, y: neckBottom - filletLeft))
            path.addQuadCurve(to: CGPoint(x: neckLeftX - filletLeft, y: neckBottom), control: CGPoint(x: neckLeftX, y: neckBottom))
            path.addLine(to: CGPoint(x: trayLeft + filletLeft, y: neckBottom))
            path.addQuadCurve(to: CGPoint(x: trayLeft, y: neckBottom + filletLeft), control: CGPoint(x: trayLeft, y: neckBottom))
        }
        path.addLine(to: CGPoint(x: trayLeft, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: trayLeft + bottom, y: rect.maxY), control: CGPoint(x: trayLeft, y: rect.maxY))
        path.addLine(to: CGPoint(x: trayRight - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: trayRight, y: rect.maxY - bottom), control: CGPoint(x: trayRight, y: rect.maxY))
        if right > 0.5, filletRight > 0 {
            path.addLine(to: CGPoint(x: trayRight, y: neckBottom + filletRight))
            path.addQuadCurve(to: CGPoint(x: trayRight - filletRight, y: neckBottom), control: CGPoint(x: trayRight, y: neckBottom))
            path.addLine(to: CGPoint(x: neckRightX + filletRight, y: neckBottom))
            path.addQuadCurve(to: CGPoint(x: neckRightX, y: neckBottom - filletRight), control: CGPoint(x: neckRightX, y: neckBottom))
        }
        path.addLine(to: CGPoint(x: neckRightX, y: rect.minY + shoulder))
        path.addQuadCurve(to: CGPoint(x: neckRightX + shoulder, y: rect.minY), control: CGPoint(x: neckRightX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// Sizes and timing shared by the Island's states.
public enum IslandMetrics {
    public static let shoulderRadius: CGFloat = 6
    public static let compactBottomRadius: CGFloat = 8
    public static let openBottomRadius: CGFloat = 22
    /// The tray's content below the menu bar.
    public static let trayContentSize = CGSize(width: 580, height: 170)
    /// A banner's content below the menu bar.
    public static let bannerContentSize = CGSize(width: 380, height: 64)
    /// The default width of each ear.
    public static let defaultEarWidth: CGFloat = 34

    /// How long a change of shape takes. Reduce Motion cuts the spring, so nothing is
    /// left to wait for.
    public static func transitionWait(reduceMotion: Bool) -> Duration {
        reduceMotion ? .zero : .milliseconds(380)
    }

    /// The spring for a change of shape, or none with Reduce Motion (NS-SURF-016).
    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82)
    }
}
