// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct TabRailAppearance: Equatable, Sendable {
    static let segmentWidthRange: ClosedRange<CGFloat> = 1 ... 12
    static let segmentGapRange: ClosedRange<CGFloat> = 0 ... 16
    static let `default` = TabRailAppearance()

    var segmentWidth: CGFloat
    var segmentGap: CGFloat
    var activeColor: AppThemeColor?
    var inactiveColor: AppThemeColor?

    init(
        segmentWidth: CGFloat = TabRailMetrics.segmentWidth,
        segmentGap: CGFloat = TabRailMetrics.preferredSegmentGap,
        activeColor: AppThemeColor? = nil,
        inactiveColor: AppThemeColor? = nil
    ) {
        self.segmentWidth = Self.clamped(
            segmentWidth, to: Self.segmentWidthRange, fallback: TabRailMetrics.segmentWidth
        )
        self.segmentGap = Self.clamped(
            segmentGap, to: Self.segmentGapRange, fallback: TabRailMetrics.preferredSegmentGap
        )
        self.activeColor = activeColor
        self.inactiveColor = inactiveColor
    }

    var trackWidth: CGFloat {
        TabRailMetrics.trackWidth + segmentWidth - TabRailMetrics.segmentWidth
    }

    func selectedColor(hovered: Bool) -> NSColor {
        guard let activeColor else { return TabRailMetrics.selectedColor(hovered: hovered) }
        return Self.nsColor(activeColor, alphaBoost: hovered ? 0.1 : 0, maximum: 1)
    }

    func unselectedColor(hovered: Bool, railHovered: Bool) -> NSColor {
        guard let inactiveColor else {
            return TabRailMetrics.unselectedColor(hovered: hovered, railHovered: railHovered)
        }
        return Self.nsColor(inactiveColor, alphaBoost: hovered ? 0.24 : (railHovered ? 0.08 : 0), maximum: 1)
    }

    private static func clamped(_ value: CGFloat, to range: ClosedRange<CGFloat>, fallback: CGFloat) -> CGFloat {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private static func nsColor(_ color: AppThemeColor, alphaBoost: CGFloat, maximum: CGFloat) -> NSColor {
        NSColor(
            srgbRed: CGFloat(color.red) / 255,
            green: CGFloat(color.green) / 255,
            blue: CGFloat(color.blue) / 255,
            alpha: min(maximum, CGFloat(color.alpha) + alphaBoost)
        )
    }
}
