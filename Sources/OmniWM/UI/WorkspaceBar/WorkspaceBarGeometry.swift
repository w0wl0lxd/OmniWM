// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct WorkspaceBarSplitLayout: Equatable {
    let activeFrame: CGRect
    let secondaryFrame: CGRect?
}

struct WorkspaceBarZones: Equatable {
    let notch: ClosedRange<CGFloat>?
    let mode: WorkspaceBarFullWidthNotchMode

    func resizeAnchor(for lane: ShellLane, vertical: Bool) -> CGPoint? {
        let fraction: CGFloat
        switch lane {
        case .leading: fraction = 0
        case .trailing: fraction = 1
        case .center:
            switch mode {
            case .leftOfNotch where notch != nil: fraction = 1
            case .rightOfNotch where notch != nil: fraction = 0
            case .splitAroundNotch where notch != nil: return nil
            default: fraction = 0.5
            }
        }
        return vertical ? CGPoint(x: 0, y: fraction) : CGPoint(x: fraction, y: 0)
    }
}

struct WorkspaceBarSplitAvailableWidths: Equatable {
    let active: CGFloat
    let secondary: CGFloat
}

private struct WorkspaceBarSplitMetrics {
    let frame: CGRect
    let activeAnchor: CGFloat
    let secondaryAnchor: CGFloat
    let availableActive: CGFloat
    let availableSecondary: CGFloat
    let inverted: Bool
}

struct WorkspaceBarGeometry: Equatable {
    static let cornerRadius: CGFloat = 8
    static let notchGap: CGFloat = 8
    static let minimumSplitSideSpace: CGFloat = 60
    static let minimumIslandWidth: CGFloat = 40
    let effectivePosition: WorkspaceBarPosition
    let menuBarHeight: CGFloat
    let barHeight: CGFloat
    let reservedInsets: Struts
    var menuTitleExtent: CGFloat?

    fileprivate static func finite(_ value: CGFloat, fallback: CGFloat = 0) -> CGFloat {
        value.isFinite ? value : fallback
    }

    fileprivate static func finite(_ value: Double, fallback: CGFloat = 0) -> CGFloat {
        value.isFinite ? CGFloat(value) : fallback
    }

    static func resolve(
        monitor: Monitor,
        resolved: ResolvedBarSettings,
        isVisible: Bool,
        menuBarHeight: CGFloat? = nil,
        menuTitleExtent: CGFloat? = nil
    ) -> WorkspaceBarGeometry {
        let resolvedMenuBarHeight = menuBarHeight.map { finite($0) } ?? self.menuBarHeight(for: monitor)
        let isFill = resolved.notchMode == .fillLeftOfNotch
        let effectivePosition = isFill ? WorkspaceBarPosition.overlappingMenuBar : effectivePosition(
            for: monitor,
            resolved: resolved
        )
        let barHeight = isFill ? resolvedMenuBarHeight : max(0, finite(resolved.height))
        let reservedInset = resolved.autoHide ? 0 : (isVisible && resolved.reserveLayoutSpace ? barHeight : 0)

        var insets = Struts.zero
        switch effectivePosition {
        case .overlappingMenuBar:
            if reservedInset > 0 {
                let y = isFill
                    ? monitor.frame.maxY - barHeight
                    : overMenuBarOriginY(monitor: monitor, resolved: resolved, barHeight: barHeight)
                insets.top = max(0, monitor.visibleFrame.maxY - y)
            }
        case .belowMenuBar:
            if reservedInset > 0 {
                let visibleMenuBarHeight = max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
                insets.top = reservedInset + max(0, resolvedMenuBarHeight - visibleMenuBarHeight)
            }
        case .bottom: insets.bottom = reservedInset
        case .left: insets.left = reservedInset
        case .right: insets.right = reservedInset
        }
        return WorkspaceBarGeometry(
            effectivePosition: effectivePosition,
            menuBarHeight: resolvedMenuBarHeight,
            barHeight: barHeight,
            reservedInsets: insets,
            menuTitleExtent: menuTitleExtent
        )
    }

    static func overMenuBarOriginY(monitor: Monitor, resolved: ResolvedBarSettings, barHeight: CGFloat) -> CGFloat {
        let top = resolved.fullWidth
            ? monitor.frame.maxY - barHeight
            : min(monitor.visibleFrame.maxY, monitor.frame.maxY - menuBarHeight(for: monitor))
        return constrainedOriginY(top + finite(resolved.yOffset), height: barHeight, screenFrame: monitor.frame)
    }

    static func constrainedOriginY(_ originY: CGFloat, height: CGFloat, screenFrame: CGRect) -> CGFloat {
        max(screenFrame.minY, min(finite(originY, fallback: screenFrame.minY), screenFrame.maxY - finite(height)))
    }

    func frame(
        fittingLength: CGFloat,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> CGRect {
        if resolved.notchMode == .fillLeftOfNotch {
            return fillLeftOfNotchFrame(for: monitor, requestedWidth: resolved.fillLeftOfNotchWidth?.points)
        }
        if resolved.fullWidth {
            return fullWidthFrame(monitor: monitor, resolved: resolved)
        }

        let safeFittingLength = Self.finite(fittingLength)
        let xOffset = Self.finite(resolved.xOffset)
        let yOffset = Self.finite(resolved.yOffset)
        if effectivePosition.isVertical {
            let length = min(max(safeFittingLength, Self.minimumIslandWidth), monitor.visibleFrame.height)
            return CGRect(
                x: (effectivePosition == .left ? monitor.visibleFrame.minX : monitor.visibleFrame.maxX - barHeight)
                    + xOffset,
                y: monitor.visibleFrame.midY - length / 2 + yOffset,
                width: barHeight, height: length
            )
        }
        let width = min(
            max(safeFittingLength, Self.minimumIslandWidth),
            availableWidth(monitor: monitor, resolved: resolved)
        )
        let centerX = effectivePosition == .bottom ? monitor.visibleFrame.midX : monitor.frame.midX
        let x: CGFloat
        if let anchor = rightOfNotchAnchor(monitor: monitor, resolved: resolved) {
            x = max(anchor, anchor + xOffset)
        } else {
            x = centerX - width / 2 + xOffset
        }

        return CGRect(
            x: x,
            y: islandOriginY(monitor: monitor, resolved: resolved),
            width: width,
            height: barHeight
        )
    }

    private func islandOriginY(monitor: Monitor, resolved: ResolvedBarSettings) -> CGFloat {
        effectivePosition == .overlappingMenuBar
            ? Self.overMenuBarOriginY(monitor: monitor, resolved: resolved, barHeight: barHeight)
            : originY(for: monitor) + Self.finite(resolved.yOffset)
    }

    func zones(frame: CGRect, monitor: Monitor, resolved: ResolvedBarSettings) -> WorkspaceBarZones? {
        if resolved.notchMode == .fillLeftOfNotch {
            return WorkspaceBarZones(notch: nil, mode: .off)
        }
        guard resolved.fullWidth else { return nil }
        let notch = effectivePosition == .overlappingMenuBar && monitor.hasNotch ? monitor.notchRange : nil
        return WorkspaceBarZones(
            notch: notch.map { $0.lowerBound - frame.minX ... $0.upperBound - frame.minX },
            mode: resolved.fullWidthNotchMode
        )
    }

    private func fullWidthFrame(monitor: Monitor, resolved: ResolvedBarSettings) -> CGRect {
        let visible = monitor.visibleFrame
        if effectivePosition.isVertical {
            return CGRect(
                x: (effectivePosition == .left ? visible.minX : visible.maxX - barHeight)
                    + Self.finite(resolved.xOffset),
                y: visible.minY,
                width: barHeight,
                height: visible.height
            )
        }
        let overMenuBar = effectivePosition == .overlappingMenuBar
        let span = overMenuBar || resolved.fullWidthIgnoresDock ? monitor.frame : visible
        return CGRect(
            x: span.minX,
            y: overMenuBar
                ? Self.overMenuBarOriginY(monitor: monitor, resolved: resolved, barHeight: barHeight)
                : Self.constrainedOriginY(
                    originY(for: monitor) + Self.finite(resolved.yOffset),
                    height: barHeight,
                    screenFrame: monitor.frame
                ),
            width: span.width,
            height: barHeight
        )
    }

    func autoHideRegions(
        frame: CGRect,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> (activation: CGRect, retention: CGRect) {
        let activation: CGRect
        let retention: CGRect
        switch effectivePosition {
        case .overlappingMenuBar,
             .belowMenuBar:
            let edge = resolved.yOffset == 0 || resolved.notchMode == .fillLeftOfNotch
                ? monitor.frame.maxY : frame.maxY
            activation = CGRect(x: frame.minX, y: edge - 1, width: frame.width, height: 1)
            retention = CGRect(
                x: monitor.frame.minX,
                y: frame.minY,
                width: monitor.frame.width,
                height: edge - frame.minY
            )
        case .bottom:
            activation = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1)
            retention = CGRect(x: monitor.frame.minX, y: frame.minY, width: monitor.frame.width, height: frame.height)
        case .left:
            activation = CGRect(x: frame.minX, y: frame.minY, width: 1, height: frame.height)
            retention = CGRect(x: frame.minX, y: monitor.frame.minY, width: frame.width, height: monitor.frame.height)
        case .right:
            activation = CGRect(x: frame.maxX - 1, y: frame.minY, width: 1, height: frame.height)
            retention = CGRect(x: frame.minX, y: monitor.frame.minY, width: frame.width, height: monitor.frame.height)
        }
        return (activation.intersection(monitor.frame), retention.intersection(monitor.frame))
    }

    func availableWidth(monitor: Monitor, resolved: ResolvedBarSettings) -> CGFloat {
        guard let anchor = rightOfNotchAnchor(monitor: monitor, resolved: resolved) else {
            return monitor.frame.width
        }
        let originX = max(anchor, anchor + Self.finite(resolved.xOffset))
        return max(0, monitor.frame.maxX - originX)
    }

    private func rightOfNotchAnchor(monitor: Monitor, resolved: ResolvedBarSettings) -> CGFloat? {
        guard resolved.notchMode == .rightOfNotch, monitor.hasNotch,
              let notch = monitor.notchRange
        else { return nil }
        let anchor = notch.upperBound + Self.notchGap
        return max(anchor, titleClearance(on: monitor) ?? anchor)
    }

    func originY(for monitor: Monitor) -> CGFloat {
        switch effectivePosition {
        case .overlappingMenuBar:
            min(monitor.visibleFrame.maxY, monitor.frame.maxY - menuBarHeight)
        case .belowMenuBar:
            min(monitor.visibleFrame.maxY, monitor.frame.maxY - menuBarHeight) - barHeight
        case .bottom,
             .left,
             .right: monitor.visibleFrame.minY
        }
    }

    static func effectivePosition(
        for monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarPosition {
        if monitor.hasNotch,
           resolved.notchMode == .moveBelowMenuBar
           || (resolved.notchMode == .rightOfNotch && monitor.notchRange == nil),
           resolved.position == .overlappingMenuBar
        {
            return .belowMenuBar
        }
        return resolved.position
    }

    static let hiddenMenuBarHeight: CGFloat = 28

    static func menuBarHeight(for monitor: Monitor) -> CGFloat {
        let height = monitor.frame.maxY - monitor.visibleFrame.maxY
        return max(monitor.notchHeight, height > 1 ? height : hiddenMenuBarHeight)
    }
}

extension WorkspaceBarGeometry {
    func splitFrame(
        activeWidth: CGFloat,
        secondaryWidth: CGFloat?,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarSplitLayout? {
        guard let metrics = splitMetrics(monitor: monitor, resolved: resolved) else { return nil }

        let zoneWidth = min(
            max(Self.finite(resolved.notchActiveZoneWidth), Self.minimumSplitSideSpace),
            metrics.availableActive
        )
        let y = islandOriginY(monitor: monitor, resolved: resolved)
        let activeSize = max(Self.finite(activeWidth), Self.minimumIslandWidth)
        var active = if activeSize <= zoneWidth {
            CGRect(
                x: metrics.activeAnchor - zoneWidth / 2 - activeSize / 2,
                y: y,
                width: activeSize,
                height: barHeight
            )
        } else {
            CGRect(
                x: metrics.activeAnchor - min(activeSize, metrics.availableActive),
                y: y,
                width: min(activeSize, metrics.availableActive),
                height: barHeight
            )
        }
        var secondary = secondaryWidth.map { rawWidth in
            let safeSecondary = max(0, Self.finite(rawWidth))
            return CGRect(
                x: metrics.secondaryAnchor,
                y: y,
                width: min(safeSecondary, metrics.availableSecondary),
                height: barHeight
            )
        }

        if metrics.inverted {
            active = Self.mirrored(active, in: metrics.frame)
            secondary = secondary.map { Self.mirrored($0, in: metrics.frame) }
        }

        let dx = Self.finite(resolved.xOffset)
        active = active.offsetBy(dx: dx, dy: 0)
        secondary = secondary?.offsetBy(dx: dx, dy: 0)
        if effectivePosition == .overlappingMenuBar, monitor.hasNotch, let notch = monitor.notchRange {
            active = Self.cleared(active, of: notch, onLeft: !metrics.inverted)
            secondary = secondary.map { Self.cleared($0, of: notch, onLeft: metrics.inverted) }
        }
        return WorkspaceBarSplitLayout(activeFrame: active, secondaryFrame: secondary)
    }

    // The horizontal offset moves both islands the same way, so one of them can end up under the notch.
    private static func cleared(_ rect: CGRect, of notch: ClosedRange<CGFloat>, onLeft: Bool) -> CGRect {
        var rect = rect
        rect.origin.x = onLeft
            ? min(rect.minX, notch.lowerBound - notchGap - rect.width)
            : max(rect.minX, notch.upperBound + notchGap)
        return rect
    }

    func splitAvailableWidths(
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarSplitAvailableWidths? {
        guard let metrics = splitMetrics(monitor: monitor, resolved: resolved) else { return nil }
        return WorkspaceBarSplitAvailableWidths(
            active: metrics.availableActive,
            secondary: metrics.availableSecondary
        )
    }

    private func splitMetrics(
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarSplitMetrics? {
        guard resolved.notchMode.isSplit else { return nil }

        let frame = monitor.frame
        let virtualNotch = frame.midX ... frame.midX
        let notch = monitor.hasNotch ? (monitor.notchRange ?? virtualNotch) : virtualNotch
        let inverted = resolved.notchMode == .splitActiveRight
        let oriented = inverted ? Self.mirrored(notch, in: frame) : notch
        let activeAnchor = oriented.lowerBound - Self.notchGap
        let secondaryAnchor = oriented.upperBound + Self.notchGap
        let availableActive = activeAnchor - frame.minX
        let availableSecondary = frame.maxX - secondaryAnchor
        guard availableActive >= Self.minimumSplitSideSpace,
              availableSecondary >= Self.minimumSplitSideSpace
        else {
            return nil
        }
        let clamped = clampedToMenuTitles(
            active: availableActive,
            secondary: availableSecondary,
            anchors: (activeAnchor, secondaryAnchor),
            frame: frame,
            inverted: inverted
        )
        return WorkspaceBarSplitMetrics(
            frame: frame,
            activeAnchor: activeAnchor,
            secondaryAnchor: secondaryAnchor,
            availableActive: clamped.active,
            availableSecondary: clamped.secondary,
            inverted: inverted
        )
    }

    fileprivate static func mirroredX(_ x: CGFloat, in frame: CGRect) -> CGFloat {
        frame.minX + frame.maxX - x
    }

    private static func mirrored(_ range: ClosedRange<CGFloat>, in frame: CGRect) -> ClosedRange<CGFloat> {
        mirroredX(range.upperBound, in: frame) ... mirroredX(range.lowerBound, in: frame)
    }

    private static func mirrored(_ rect: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: mirroredX(rect.maxX, in: frame), y: rect.minY, width: rect.width, height: rect.height)
    }
}

extension WorkspaceBarGeometry {
    static func automaticFillLeftOfNotchWidth(on monitor: Monitor) -> CGFloat {
        let frame = monitor.frame
        let virtualNotch = frame.midX ... frame.midX
        let notch = monitor.hasNotch ? (monitor.notchRange ?? virtualNotch) : virtualNotch
        return max(0, notch.lowerBound - notchGap - frame.minX)
    }

    private func fillLeftOfNotchFrame(for monitor: Monitor, requestedWidth: Double?) -> CGRect {
        let frame = monitor.frame
        let available = Self.automaticFillLeftOfNotchWidth(on: monitor)
        let width = requestedWidth.map {
            min(available, max(Self.finite($0), Self.minimumIslandWidth))
        } ?? available
        return CGRect(
            x: frame.minX,
            y: frame.maxY - menuBarHeight,
            width: width,
            height: menuBarHeight
        )
    }
}

extension WorkspaceBarGeometry {
    fileprivate func titleClearance(on monitor: Monitor) -> CGFloat? {
        guard effectivePosition == .overlappingMenuBar else { return nil }
        return menuTitleExtent.map { monitor.frame.minX + $0 + Self.notchGap }
    }

    fileprivate func clampedToMenuTitles(
        active: CGFloat,
        secondary: CGFloat,
        anchors: (active: CGFloat, secondary: CGFloat),
        frame: CGRect,
        inverted: Bool
    ) -> (active: CGFloat, secondary: CGFloat) {
        guard effectivePosition == .overlappingMenuBar,
              let extent = menuTitleExtent
        else { return (active, secondary) }
        let clearance = frame.minX + extent + Self.notchGap
        if inverted {
            let limit = Self.mirroredX(clearance, in: frame) - anchors.secondary
            return (active, max(Self.minimumIslandWidth, min(secondary, limit)))
        }
        return (max(Self.minimumIslandWidth, min(active, anchors.active - clearance)), secondary)
    }
}
