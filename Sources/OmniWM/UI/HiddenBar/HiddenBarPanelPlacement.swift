// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct HiddenBarPanelPlacement: Equatable {
    static let continuousCornerReach: CGFloat = 1.52866
    static let liftMargin: CGFloat = 10
    static let alongPadding: CGFloat = 4

    struct WorkspaceBar: Equatable {
        let monitorId: Monitor.ID
        let frame: CGRect
        let backgroundStyle: WorkspaceBarSnapshot.BackgroundStyle
        let backgroundOpacity: Double
    }

    struct Join: Equatable {
        let monitorId: Monitor.ID
        let edge: PopupAttachment.Edge
    }

    private struct Spans {
        let span: ClosedRange<CGFloat>
        let seam: ClosedRange<CGFloat>
        let hasEars: Bool
    }

    let attachment: PopupAttachment
    let visibleFrame: CGRect
    var workspaceBar: WorkspaceBar?

    var isVertical: Bool {
        attachment.edge == .left || attachment.edge == .right
    }

    var join: Join? {
        guard let workspaceBar else { return nil }
        if attachment.edge == .below, workspaceBar.frame.minY > visibleFrame.maxY {
            return nil
        }
        return Join(monitorId: workspaceBar.monitorId, edge: attachment.edge)
    }

    var cellHeight: CGFloat {
        guard let bar = workspaceBar?.frame,
              bar.size.hasFinitePositiveDimensions()
        else { return 20 }
        return max(20, (isVertical ? bar.width : bar.height) - 4)
    }

    var maxContentHeight: CGFloat {
        guard visibleFrame.height.isFinite else { return 1 }
        return max(1, visibleFrame.height - 16 - Self.alongPadding * 2)
    }

    var maxContentWidth: CGFloat {
        guard visibleFrame.width.isFinite else { return 1 }
        return max(1, visibleFrame.width - 16 - Self.alongPadding * 2)
    }

    func layout(size: CGSize) -> HiddenBarPanelLayout {
        let safeSize = size.hasFinitePositiveDimensions() ? size : CGSize(width: 1, height: 1)
        let safeVisibleFrame = Self.sanitizedVisibleFrame(visibleFrame, fallbackSize: safeSize)
        let anchored = Self.finiteFrame(
            attachment.frame(size: safeSize, visibleFrame: safeVisibleFrame),
            fallbackOrigin: safeVisibleFrame.origin,
            fallbackSize: safeSize
        )
        guard let workspaceBar, Self.isFinitePositiveRect(workspaceBar.frame) else {
            return HiddenBarPanelLayout(frame: anchored, body: anchored, seam: nil, hasEars: false)
        }
        return joinedLayout(
            anchored: anchored,
            size: safeSize,
            workspaceBar: workspaceBar,
            visibleFrame: safeVisibleFrame
        )
    }

    private func joinedLayout(
        anchored: CGRect,
        size: CGSize,
        workspaceBar: WorkspaceBar,
        visibleFrame: CGRect
    ) -> HiddenBarPanelLayout {
        let bar = workspaceBar.frame
        guard self.join != nil else {
            let detached = CGRect(
                x: anchored.minX,
                y: visibleFrame.maxY - size.height,
                width: size.width,
                height: size.height
            )
            return HiddenBarPanelLayout(frame: detached, body: detached, seam: nil, hasEars: false)
        }
        let reach = workspaceBar.backgroundStyle == .solidBlack ? 0 : WorkspaceBarGeometry.cornerRadius * Self
            .continuousCornerReach
        let join = joinSpans(
            start: isVertical ? anchored.minY : anchored.minX,
            length: isVertical ? size.height : size.width,
            bar: isVertical ? bar.minY ... bar.maxY : bar.minX ... bar.maxX,
            reach: reach,
            visibleFrame: visibleFrame
        )
        let depth = isVertical ? size.width : size.height
        let margin = Self.liftMargin
        let span = join.span.lowerBound
        let length = join.span.upperBound - join.span.lowerBound
        let seamStart = join.seam.lowerBound
        let seamLength = join.seam.upperBound - join.seam.lowerBound
        let body: CGRect
        let frame: CGRect
        let seam: CGRect
        switch attachment.edge {
        case .below:
            body = CGRect(x: span, y: bar.minY - depth, width: length, height: depth)
            frame = CGRect(x: span - margin, y: body.minY - margin, width: length + margin * 2, height: depth + margin)
            seam = CGRect(x: seamStart, y: bar.minY - 1, width: seamLength, height: 1)
        case .above:
            body = CGRect(x: span, y: bar.maxY, width: length, height: depth)
            frame = CGRect(x: span - margin, y: bar.maxY, width: length + margin * 2, height: depth + margin)
            seam = CGRect(x: seamStart, y: bar.maxY, width: seamLength, height: 1)
        case .right:
            body = CGRect(x: bar.maxX, y: span, width: depth, height: length)
            frame = CGRect(x: bar.maxX, y: span - margin, width: depth + margin, height: length + margin * 2)
            seam = CGRect(x: bar.maxX, y: seamStart, width: 1, height: seamLength)
        case .left:
            body = CGRect(x: bar.minX - depth, y: span, width: depth, height: length)
            frame = CGRect(x: body.minX - margin, y: span - margin, width: depth + margin, height: length + margin * 2)
            seam = CGRect(x: bar.minX - 1, y: seamStart, width: 1, height: seamLength)
        }
        return HiddenBarPanelLayout(frame: frame, body: body, seam: seam, hasEars: join.hasEars)
    }

    private func joinSpans(
        start: CGFloat, length: CGFloat, bar: ClosedRange<CGFloat>, reach: CGFloat, visibleFrame: CGRect
    ) -> Spans {
        let radius = WorkspaceBarGeometry.cornerRadius
        if start - radius >= bar.lowerBound + reach, start + length + radius <= bar.upperBound - reach {
            return Spans(
                span: start ... start + length,
                seam: start - radius ... start + length + radius,
                hasEars: true
            )
        }
        let lowerBound = (isVertical ? visibleFrame.minY : visibleFrame.minX) + Self.liftMargin
        let upperBound = (isVertical ? visibleFrame.maxY : visibleFrame.maxX) - Self.liftMargin
        if length <= bar.upperBound - bar.lowerBound {
            let clampedLow = max(bar.lowerBound, lowerBound)
            let clampedHigh = min(bar.upperBound, upperBound)
            if clampedLow <= clampedHigh, clampedHigh - clampedLow >= length {
                let clampedBar = clampedLow ... clampedHigh
                return Spans(span: clampedBar, seam: clampedBar, hasEars: false)
            }
            if upperBound >= lowerBound {
                let width = min(length, upperBound - lowerBound)
                let centered = (bar.lowerBound + bar.upperBound - width) / 2
                let origin = min(max(centered, lowerBound), upperBound - width)
                let span = origin ... origin + width
                let seamLow = max(bar.lowerBound, span.lowerBound)
                let seamHigh = min(bar.upperBound, span.upperBound)
                let seam = seamLow <= seamHigh ? seamLow ... seamHigh : span
                return Spans(span: span, seam: seam, hasEars: false)
            }
        }
        let width = max(length, bar.upperBound - bar.lowerBound + reach * 2)
        let lower = (isVertical ? visibleFrame.minY : visibleFrame.minX) + 8
        let upper = (isVertical ? visibleFrame.maxY : visibleFrame.maxX) - 8 - width
        let centered = (bar.lowerBound + bar.upperBound - width) / 2
        let origin = upper >= lower ? min(max(centered, lower), upper) : lower
        let seamLow = max(bar.lowerBound, origin)
        let seamHigh = min(bar.upperBound, origin + width)
        let seam = seamLow <= seamHigh ? seamLow ... seamHigh : origin ... origin + width
        return Spans(span: origin ... origin + width, seam: seam, hasEars: false)
    }

    private static func isFinitePositiveRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.hasFinitePositiveDimensions()
    }

    private static func sanitizedVisibleFrame(_ rect: CGRect, fallbackSize: CGSize) -> CGRect {
        isFinitePositiveRect(rect) ? rect : CGRect(origin: .zero, size: fallbackSize)
    }

    private static func finiteFrame(
        _ rect: CGRect,
        fallbackOrigin: CGPoint,
        fallbackSize: CGSize
    ) -> CGRect {
        isFinitePositiveRect(rect) ? rect : CGRect(origin: fallbackOrigin, size: fallbackSize)
    }
}

struct HiddenBarPanelLayout: Equatable {
    let frame: CGRect
    let body: CGRect
    let seam: CGRect?
    let hasEars: Bool

    var squaresBar: Bool {
        seam != nil && !hasEars
    }

    init(frame: CGRect, body: CGRect, seam: CGRect?, hasEars: Bool) {
        self.frame = frame
        self.body = Self.localRect(body, in: frame)
        self.seam = seam.map { Self.localRect($0, in: frame) }
        self.hasEars = hasEars
    }

    private static func localRect(_ rect: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}
