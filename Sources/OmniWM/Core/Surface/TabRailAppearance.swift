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
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        return Self.nsColor(activeColor, lighten: hovered ? 0.1 : 0, opaque: reduceTransparency)
    }

    func unselectedColor(hovered: Bool, railHovered: Bool) -> NSColor {
        guard let inactiveColor else {
            return TabRailMetrics.unselectedColor(hovered: hovered, railHovered: railHovered)
        }
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return Self.nsColor(
            inactiveColor,
            lighten: hovered ? 0.24 : (railHovered ? 0.08 : 0),
            opaque: increaseContrast
        )
    }

    private static func clamped(_ value: CGFloat, to range: ClosedRange<CGFloat>, fallback: CGFloat) -> CGFloat {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    // Hover raises the alpha of a translucent colour and mixes an opaque one toward white,
    // so a custom colour keeps the hover feedback of the system colours.
    private static func nsColor(_ color: AppThemeColor, lighten: CGFloat, opaque: Bool) -> NSColor {
        let mix = min(1, max(0, lighten))
        func channel(_ value: UInt8) -> CGFloat {
            let base = CGFloat(value) / 255
            return base + (1 - base) * mix
        }
        let baseAlpha = opaque ? 1 : CGFloat(color.alpha)
        return NSColor(
            srgbRed: channel(color.red),
            green: channel(color.green),
            blue: channel(color.blue),
            alpha: min(1, baseAlpha + lighten)
        )
    }
}
