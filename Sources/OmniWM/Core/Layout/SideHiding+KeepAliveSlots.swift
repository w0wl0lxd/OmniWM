// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct KeepAliveSlotContext {
    let size: CGSize
    let host: HiddenPlacementMonitorContext
    let resolver: HiddenWindowPlacementResolver
    let x: CGFloat

    static func resolveOrigin(
        size: CGSize,
        target: KeepAliveHostEdge,
        state: inout KeepAliveEdgeAssignmentState,
        resolver: HiddenWindowPlacementResolver,
        reveal: CGFloat
    ) -> CGPoint? {
        let host = target.host
        guard host.visibleFrame.height >= 1 else { return nil }
        let x = target.edge == .minimum
            ? host.frame.minX - size.width + reveal
            : host.frame.maxX - reveal
        let context = Self(size: size, host: host, resolver: resolver, x: x)

        if let topOrigin = context.resolveTopCornerSlot(state: &state) {
            return topOrigin
        }
        if let bottomOrigin = context.resolveBottomCornerSlot(state: &state) {
            return bottomOrigin
        }
        return context.resolveInteriorOrOverflowSlot(state: &state)
    }

    @inline(__always)
    private func canPlace(at y: CGFloat) -> Bool {
        resolver.isZeroCostPlacement(
            for: CGRect(x: x, y: y, width: size.width, height: size.height),
            on: host
        )
    }

    @inline(__always)
    private static func spansOverlap(_ lhs: Range<CGFloat>, _ rhs: Range<CGFloat>) -> Bool {
        lhs.lowerBound < rhs.upperBound && rhs.lowerBound < lhs.upperBound
    }

    private func resolveTopCornerSlot(
        state: inout KeepAliveEdgeAssignmentState
    ) -> CGPoint? {
        guard !state.hasTopCorner else { return nil }
        let topY = host.visibleFrame.maxY - size.height
        guard canPlace(at: topY) else { return nil }
        state.hasTopCorner = true
        state.placedVerticalSpans.append(topY ..< (topY + size.height))
        return CGPoint(x: x, y: topY)
    }

    private func resolveBottomCornerSlot(
        state: inout KeepAliveEdgeAssignmentState
    ) -> CGPoint? {
        guard !state.hasBottomCorner else { return nil }
        let visible = host.visibleFrame
        let topReserved: CGFloat = state.hasTopCorner ? 1 : 0
        guard topReserved + 1 <= visible.height else { return nil }

        let height = size.height
        let maxTopAllowed = visible.maxY - topReserved - height
        let standardBottomY = min(visible.minY, maxTopAllowed)
        let existingCoversBottomCorner = state.placedVerticalSpans.contains {
            $0.lowerBound < visible.minY + 1 && $0.upperBound > visible.minY
        }
        if existingCoversBottomCorner,
           let lowestLowerBound = state.placedVerticalSpans.map(\.lowerBound).min()
        {
            let nonOverlappingBelowY = min(lowestLowerBound - height, maxTopAllowed)
            if canPlace(at: nonOverlappingBelowY) {
                state.hasBottomCorner = true
                state.placedVerticalSpans.append(nonOverlappingBelowY ..< (nonOverlappingBelowY + height))
                return CGPoint(x: x, y: nonOverlappingBelowY)
            }
        }
        guard canPlace(at: standardBottomY) else { return nil }
        state.hasBottomCorner = true
        state.placedVerticalSpans.append(standardBottomY ..< (standardBottomY + height))
        return CGPoint(x: x, y: standardBottomY)
    }

    private func resolveInteriorOrOverflowSlot(
        state: inout KeepAliveEdgeAssignmentState
    ) -> CGPoint? {
        // Additional exempt windows sharing an already-occupied edge: prefer non-overlapping
        // vertical spans first, then fall back to an interior span that preserves active corners.
        let visible = host.visibleFrame
        let height = size.height
        let topGuard: CGFloat = state.hasTopCorner ? 1 : 0
        let bottomGuard: CGFloat = state.hasBottomCorner ? 1 : 0
        let interiorMinY = visible.minY + bottomGuard
        let interiorMaxY = visible.maxY - topGuard
        let sortedSpans = state.placedVerticalSpans.sorted { $0.lowerBound < $1.lowerBound }

        if let gapOrigin = resolveNonOverlappingGapSlot(
            sortedSpans: sortedSpans,
            interiorMinY: interiorMinY,
            interiorMaxY: interiorMaxY,
            state: &state
        ) {
            return gapOrigin
        }

        if let lowestLowerBound = sortedSpans.first?.lowerBound {
            let belowAllY = min(lowestLowerBound - height, interiorMaxY - height)
            if canPlace(at: belowAllY) {
                state.placedVerticalSpans.append(belowAllY ..< (belowAllY + height))
                return CGPoint(x: x, y: belowAllY)
            }
        }

        let fallbackUpper = interiorMaxY - height
        let fallbackY = interiorMinY <= fallbackUpper ? max(interiorMinY, fallbackUpper) : fallbackUpper
        guard canPlace(at: fallbackY) else { return nil }
        state.placedVerticalSpans.append(fallbackY ..< (fallbackY + height))
        return CGPoint(x: x, y: fallbackY)
    }

    private func resolveNonOverlappingGapSlot(
        sortedSpans: [Range<CGFloat>],
        interiorMinY: CGFloat,
        interiorMaxY: CGFloat,
        state: inout KeepAliveEdgeAssignmentState
    ) -> CGPoint? {
        let height = size.height
        var gapCursor = interiorMinY
        for span in sortedSpans {
            let gapEnd = min(span.lowerBound, interiorMaxY)
            if gapEnd - gapCursor >= height {
                let candidateY = gapEnd - height
                let candidateSpan = candidateY ..< (candidateY + height)
                if !sortedSpans.contains(where: { Self.spansOverlap($0, candidateSpan) }),
                   canPlace(at: candidateY)
                {
                    state.placedVerticalSpans.append(candidateSpan)
                    return CGPoint(x: x, y: candidateY)
                }
            }
            gapCursor = max(gapCursor, span.upperBound)
        }
        guard interiorMaxY - gapCursor >= height else { return nil }
        let candidateY = interiorMaxY - height
        let candidateSpan = candidateY ..< (candidateY + height)
        guard !sortedSpans.contains(where: { Self.spansOverlap($0, candidateSpan) }),
              canPlace(at: candidateY)
        else {
            return nil
        }
        state.placedVerticalSpans.append(candidateSpan)
        return CGPoint(x: x, y: candidateY)
    }
}
