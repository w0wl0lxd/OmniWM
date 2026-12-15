// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct NiriGestureMomentumPlan {
    struct Landing {
        let finalOffset: Double
        let normalizedActiveColumn: Int
    }

    let viewportSpan: Double
    let strip: NiriGestureStrip
    let viewStartBounds: ClosedRange<Double>

    func landing(activeIndex: Int, currentOffset: Double) -> Landing {
        let previousActiveColumn = activeIndex.clamped(to: 0 ... strip.spans.count - 1)
        let previousActivePosition = strip.positions[previousActiveColumn]
        let rawViewStart = previousActivePosition + currentOffset
        let viewStart = rawViewStart.clamped(to: viewStartBounds)
        let viewEnd = viewStart + viewportSpan

        let currentContainerSpan = strip.spans[previousActiveColumn]
        let currentColumnOverlap = visibleOverlap(
            start: previousActivePosition,
            end: previousActivePosition + currentContainerSpan,
            viewStart: viewStart,
            viewEnd: viewEnd
        )
        let normalizedActiveColumn: Int
        if currentContainerSpan > 0, currentColumnOverlap + 0.001 >= currentContainerSpan / 2.0 {
            normalizedActiveColumn = previousActiveColumn
        } else {
            normalizedActiveColumn = bestVisibleColumn(
                previousActiveColumn: previousActiveColumn,
                viewStart: viewStart,
                viewEnd: viewEnd
            )
        }

        let normalizedActivePosition = strip.positions[normalizedActiveColumn]
        return Landing(
            finalOffset: viewStart - normalizedActivePosition,
            normalizedActiveColumn: normalizedActiveColumn
        )
    }

    private func bestVisibleColumn(
        previousActiveColumn: Int,
        viewStart: Double,
        viewEnd: Double
    ) -> Int {
        let viewportCenter = viewStart + viewportSpan / 2.0
        var bestIndex = previousActiveColumn
        var bestOverlap = -Double.infinity
        var bestCenterDistance = Double.infinity

        for (index, columnSpan) in strip.spans.enumerated() where columnSpan > 0 {
            let columnStart = strip.positions[index]
            let columnEnd = columnStart + columnSpan
            let overlap = visibleOverlap(
                start: columnStart,
                end: columnEnd,
                viewStart: viewStart,
                viewEnd: viewEnd
            )
            let centerDistance = abs((columnStart + columnEnd) / 2.0 - viewportCenter)

            if overlap > bestOverlap + 0.001 ||
                (abs(overlap - bestOverlap) <= 0.001 && centerDistance < bestCenterDistance)
            {
                bestIndex = index
                bestOverlap = overlap
                bestCenterDistance = centerDistance
            }
        }
        return bestIndex
    }

    private func visibleOverlap(
        start: Double,
        end: Double,
        viewStart: Double,
        viewEnd: Double
    ) -> Double {
        max(0, min(end, viewEnd) - max(start, viewStart))
    }
}
