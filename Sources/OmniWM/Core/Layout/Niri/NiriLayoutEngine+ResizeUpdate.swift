// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutEngine {
    struct ResizeUpdateContext {
        let resize: InteractiveResize
        let delta: CGPoint
        let monitorFrame: CGRect
        let gaps: LayoutGaps
    }

    func resizeHorizontalColumn(
        _ column: NiriContainer, context: ResizeUpdateContext,
        viewportState: ((inout ViewportState) -> Void) -> Void
    ) -> Bool {
        guard context.resize.edges.hasHorizontal else { return false }
        return resizeColumnPrimarySpan(column, context: context, viewportState: viewportState)
    }

    func resizeHorizontalWindow(
        _ windowNode: NiriWindow, column: NiriContainer, context: ResizeUpdateContext
    ) -> Bool {
        let resize = context.resize
        let delta = context.delta
        let monitorFrame = context.monitorFrame
        let gaps = context.gaps
        var changed = false
        if resize.edges.hasVertical,
           case let .weight(originalHeight)? = resize.originalWindowBaseline
        {
            var dy = delta.y

            if resize.edges.contains(.bottom) {
                dy = -dy
            }

            let pixelsPerWeight = calculateVerticalPixelsPerWeightUnit(
                column: column,
                workspaceId: resize.workspaceId,
                monitorFrame: monitorFrame,
                gaps: gaps
            )

            if pixelsPerWeight > 0, pixelsPerWeight.isFinite, dy.isFinite, originalHeight.isFinite {
                let weightDelta = dy / pixelsPerWeight
                let newWeight = originalHeight + weightDelta
                guard newWeight.isFinite else { return false }
                windowNode.size = newWeight.clamped(
                    to: resizeConfiguration.minWindowWeight ... resizeConfiguration.maxWindowWeight
                )
                changed = true
            }
        }
        return changed
    }

    func resizeVerticalWindow(
        _ windowNode: NiriWindow, column: NiriContainer, context: ResizeUpdateContext
    ) -> Bool {
        let resize = context.resize
        guard resize.edges.hasHorizontal, let windowBaseline = resize.originalWindowBaseline else {
            return false
        }
        let dx = resize.edges.contains(.left) ? -context.delta.x : context.delta.x
        guard dx.isFinite else { return false }

        switch windowBaseline {
        case let .fixedPixels(originalWidth):
            return resizeVerticalWindowFixedWidth(
                windowNode, originalWidth: originalWidth, deltaX: dx, context: context
            )
        case let .weight(originalWidthWeight):
            return resizeVerticalWindowWeight(
                windowNode, column: column, originalWeight: originalWidthWeight, deltaX: dx, context: context
            )
        }
    }

    private func resizeVerticalWindowFixedWidth(
        _ windowNode: NiriWindow, originalWidth: CGFloat, deltaX: CGFloat, context: ResizeUpdateContext
    ) -> Bool {
        guard originalWidth.isFinite else { return false }
        let constraints = windowNode.constraints.normalized()
        let minWidth = max(1, constraints.minSize.width)
        let viewportMaxWidth = max(minWidth, context.monitorFrame.width - 2 * context.gaps.horizontal)
        let constrainedMaxWidth = constraints.hasMaxWidth ? constraints.maxSize.width : viewportMaxWidth
        let maxWidth = max(minWidth, min(viewportMaxWidth, constrainedMaxWidth))
        let requestedWidth = originalWidth + deltaX
        guard requestedWidth.isFinite else { return false }
        windowNode.windowWidth = .fixed(requestedWidth.clamped(to: minWidth ... maxWidth))
        return true
    }

    private func resizeVerticalWindowWeight(
        _ windowNode: NiriWindow,
        column: NiriContainer,
        originalWeight: CGFloat,
        deltaX: CGFloat,
        context: ResizeUpdateContext
    ) -> Bool {
        let pixelsPerWeight = calculateHorizontalPixelsPerWeightUnit(
            column: column,
            workspaceId: context.resize.workspaceId,
            monitorFrame: context.monitorFrame,
            gaps: context.gaps
        )
        guard pixelsPerWeight > 0, pixelsPerWeight.isFinite, originalWeight.isFinite else { return false }
        let requestedWeight = originalWeight + deltaX / pixelsPerWeight
        guard requestedWeight.isFinite else { return false }
        let newWeight = requestedWeight.clamped(
            to: resizeConfiguration.minWindowWeight ... resizeConfiguration.maxWindowWeight
        )
        let constrainedWidth = windowNode.constraints.clampWidth(newWeight * pixelsPerWeight)
        let resolvedWeight = constrainedWidth / pixelsPerWeight
        guard resolvedWeight.isFinite else { return false }
        windowNode.windowWidth = .auto(weight: resolvedWeight)
        return true
    }

    func resizeVerticalColumn(
        _ column: NiriContainer, context: ResizeUpdateContext,
        viewportState: ((inout ViewportState) -> Void) -> Void
    ) -> Bool {
        guard context.resize.edges.hasVertical else { return false }
        return resizeColumnPrimarySpan(column, context: context, viewportState: viewportState)
    }

    private func resizeColumnPrimarySpan(
        _ column: NiriContainer, context: ResizeUpdateContext,
        viewportState: ((inout ViewportState) -> Void) -> Void
    ) -> Bool {
        let resize = context.resize
        guard let originalSpan = resize.originalContainerSpan else { return false }
        let horizontal = resize.orientation == .horizontal
        let leadingEdge = horizontal ? resize.edges.contains(.left) : resize.edges.contains(.bottom)
        let delta = horizontal ? context.delta.x : context.delta.y
        let gap = horizontal ? context.gaps.horizontal : context.gaps.vertical
        let workingSpan = horizontal ? context.monitorFrame.width : context.monitorFrame.height
        let rawDelta = leadingEdge ? -delta : delta
        let requestedSpan = originalSpan + rawDelta
        guard rawDelta.isFinite, originalSpan.isFinite, requestedSpan.isFinite,
              workingSpan.isFinite, gap.isFinite
        else { return false }
        let bounds = horizontal
            ? projectedWidthBounds(for: column, workspaceId: resize.workspaceId)
            : projectedHeightBounds(for: column, workspaceId: resize.workspaceId)
        let viewportMaxSpan = min(workingSpan - 2 * gap, column.edgePeekCap ?? .infinity)
        let maximumSpan = max(bounds.min, min(viewportMaxSpan, bounds.max ?? viewportMaxSpan))
        let span = constrainedProjectedPrimarySpan(
            requestedSpan.clamped(to: bounds.min ... maximumSpan),
            for: NiriProjectedColumn(
                column: column,
                windows: projectedWindows(in: column, workspaceId: resize.workspaceId),
                durableIndex: resize.columnIndex
            ),
            workingFrame: context.monitorFrame,
            gap: gap,
            orientation: resize.orientation
        )
        let currentSpan = horizontal ? column.cachedWidth : column.cachedHeight
        guard span.isFinite, span != currentSpan else { return false }
        beginManualPrimarySpanResize(column, in: resize.workspaceId, orientation: resize.orientation)
        applyPrimarySpanResize(span, to: column, orientation: resize.orientation)
        if let originalOffset = resize.originalViewOffset {
            let growth = span - originalSpan
            let columnIndex = resize.columnIndex
            viewportState { state in
                var offset = originalOffset
                if leadingEdge { offset += growth }
                if columnIndex < state.activeColumnIndex { offset -= growth }
                if offset.isFinite, offset != state.viewOffset { state.jumpOffset(to: offset) }
            }
        }
        return true
    }

    func applyPrimarySpanResize(
        _ span: CGFloat, to column: NiriContainer, orientation: Monitor.Orientation
    ) {
        switch orientation {
        case .horizontal:
            column.widthAnimation = nil
            column.targetWidth = nil
            column.cachedWidth = span
            column.width = .fixed(span)
            column.presetWidthIdx = nil
            column.isFullWidth = false
            column.savedWidth = nil
            column.hasManualSingleWindowWidthOverride = true
        case .vertical:
            column.heightAnimation = nil
            column.targetHeight = nil
            column.cachedHeight = span
            column.height = .fixed(span)
            column.isFullHeight = false
            column.savedHeight = nil
            column.hasManualSingleWindowHeightOverride = true
        }
    }
}
