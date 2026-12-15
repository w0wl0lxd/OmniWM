// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

enum NiriEdgeOverscroll: Equatable {
    case disabled
    case enabled(visibleFraction: CGFloat)

    init(allowed: Bool, visibleStripPercent: Int) {
        self = allowed ? .enabled(visibleFraction: CGFloat(visibleStripPercent) / 100) : .disabled
    }

    func bounds(
        firstSpan: CGFloat,
        lastSpan: CGFloat,
        totalSpan: CGFloat,
        viewportSpan: CGFloat,
        gap: CGFloat
    ) -> ClosedRange<CGFloat>? {
        guard case let .enabled(requested) = self,
              requested.isFinite, viewportSpan.isFinite, viewportSpan > 0,
              totalSpan.isFinite, totalSpan >= 0,
              firstSpan.isFinite, firstSpan >= 0,
              lastSpan.isFinite, lastSpan >= 0,
              gap.isFinite, gap >= 0
        else { return nil }
        let fraction = requested.clamped(to: 0 ... 1)
        let firstVisible = min(firstSpan, viewportSpan) * fraction
        let lastVisible = min(lastSpan, viewportSpan) * fraction
        let padding = min(gap, max(0, viewportSpan - max(firstVisible, lastVisible)))
        let lower = firstVisible + padding - viewportSpan
        let upper = totalSpan - lastVisible - padding
        return min(lower, upper) ... max(lower, upper)
    }
}
