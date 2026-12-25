// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum QuakeTerminalGeometryPolicy {
    static let minimumDimensionPercent = 10.0
    static let maximumDimensionPercent = 100.0
    static let defaultDimensionPercent = 50.0
    static let minimumFrameWidthPoints: CGFloat = 200
    static let minimumFrameHeightPoints: CGFloat = 100
    static let maximumCustomFrameDimensionPoints: CGFloat = 100_000
    static let screenContainmentTolerance: CGFloat = 1

    static func normalizedDimensionPercent(_ value: Double) -> Double {
        guard value.isFinite else { return defaultDimensionPercent }
        return min(max(value, minimumDimensionPercent), maximumDimensionPercent)
    }

    static func configuredFrameSize(
        visibleFrame: CGRect,
        widthPercent: Double,
        heightPercent: Double
    ) -> CGSize {
        let width = visibleFrame.width.isFinite && visibleFrame.width > 0
            ? visibleFrame.width * normalizedDimensionPercent(widthPercent) / 100.0
            : minimumFrameWidthPoints
        let height = visibleFrame.height.isFinite && visibleFrame.height > 0
            ? visibleFrame.height * normalizedDimensionPercent(heightPercent) / 100.0
            : minimumFrameHeightPoints
        return CGSize(width: width, height: height)
    }

    static func normalizedCustomFrame(_ frame: CGRect?) -> CGRect? {
        guard let frame else { return nil }
        guard frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.size.width.isFinite,
              frame.size.height.isFinite,
              frame.size.width >= minimumFrameWidthPoints,
              frame.size.height >= minimumFrameHeightPoints,
              frame.size.width <= maximumCustomFrameDimensionPoints,
              frame.size.height <= maximumCustomFrameDimensionPoints
        else {
            return nil
        }
        return frame
    }

    static func customFrameFits(_ frame: CGRect, in screenFrame: CGRect) -> Bool {
        guard screenFrame.width > 0, screenFrame.height > 0 else { return false }
        return screenFrame
            .insetBy(dx: -screenContainmentTolerance, dy: -screenContainmentTolerance)
            .contains(frame)
    }

    static func normalizedAnimationDuration(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        return value
    }

    static func safePlacementFrame(
        frame: CGRect,
        visibleFrame: CGRect,
        safeAreaTop: CGFloat = 0,
        topBarBottom: CGFloat? = nil
    ) -> CGRect {
        let bottom = visibleFrame.minY
        var top = visibleFrame.maxY
        if safeAreaTop.isFinite, safeAreaTop > 0, frame.height > 0, frame.maxY.isFinite {
            top = min(top, frame.maxY - safeAreaTop)
        }
        if let topBarBottom, topBarBottom.isFinite {
            top = min(top, topBarBottom)
        }
        guard visibleFrame.minX.isFinite,
              bottom.isFinite,
              visibleFrame.width.isFinite,
              top.isFinite,
              visibleFrame.width > 0,
              top > bottom
        else {
            return visibleFrame
        }
        return CGRect(x: visibleFrame.minX, y: bottom, width: visibleFrame.width, height: top - bottom)
    }

    static func clampedInteractiveFrame(_ frame: CGRect, in safeFrame: CGRect) -> CGRect {
        guard safeFrame.width > 0,
              safeFrame.height > 0,
              safeFrame.minX.isFinite,
              safeFrame.minY.isFinite,
              safeFrame.width.isFinite,
              safeFrame.height.isFinite,
              frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.size.width.isFinite,
              frame.size.height.isFinite
        else {
            return frame
        }

        let clampedWidth = min(max(frame.width, min(minimumFrameWidthPoints, safeFrame.width)), safeFrame.width)
        let clampedHeight = min(max(frame.height, min(minimumFrameHeightPoints, safeFrame.height)), safeFrame.height)
        let maxOriginX = safeFrame.maxX - clampedWidth
        let maxOriginY = safeFrame.maxY - clampedHeight
        let clampedX = min(max(frame.origin.x, safeFrame.minX), maxOriginX)
        let clampedY = min(max(frame.origin.y, safeFrame.minY), maxOriginY)
        return CGRect(x: clampedX, y: clampedY, width: clampedWidth, height: clampedHeight)
    }

    static func changedFrame(from start: CGRect, to end: CGRect) -> CGRect? {
        end == start ? nil : end
    }
}
