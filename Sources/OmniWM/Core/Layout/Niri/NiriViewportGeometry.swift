// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct NiriViewportGeometry {
    let gap: CGFloat
    let viewportSpan: CGFloat
    let orientation: Monitor.Orientation
    let workingArea: CGRect?
    let viewFrame: CGRect?
    let scale: CGFloat
    let edgeOverscroll: NiriEdgeOverscroll
    let edgePeeks: EdgePeekSpans?

    init(
        gap: CGFloat,
        viewportSpan: CGFloat,
        orientation: Monitor.Orientation,
        workingArea: CGRect? = nil,
        viewFrame: CGRect? = nil,
        scale: CGFloat = 2.0,
        edgeOverscroll: NiriEdgeOverscroll = .disabled,
        edgePeeks: EdgePeekSpans? = nil
    ) {
        self.gap = gap.isFinite ? max(0, gap) : 0
        self.viewportSpan = viewportSpan
        self.orientation = orientation
        self.workingArea = workingArea
        self.viewFrame = viewFrame
        self.scale = scale.isFinite ? max(1, scale) : 1
        self.edgeOverscroll = edgeOverscroll
        self.edgePeeks = edgePeeks.flatMap { peeks in
            let leading = peeks.leading.isFinite ? max(0, peeks.leading) : 0
            let trailing = peeks.trailing.isFinite ? max(0, peeks.trailing) : 0
            return leading > 0 || trailing > 0 ? EdgePeekSpans(leading: leading, trailing: trailing) : nil
        }
    }

    func overscrollBounds(columns: [NiriContainer]) -> ClosedRange<CGFloat>? {
        overscrollBounds(columns: columns, using: orientation.renderedSpanKeyPath)
    }

    func overscrollBounds(
        columns: [NiriContainer], using span: KeyPath<NiriContainer, CGFloat>
    ) -> ClosedRange<CGFloat>? {
        guard edgeOverscroll != .disabled, let first = columns.first, let last = columns.last else { return nil }
        let total = columns.reduce(CGFloat.zero) { $0 + $1[keyPath: span] } + CGFloat(columns.count - 1) * gap
        return edgeOverscroll.bounds(
            firstSpan: first[keyPath: span], lastSpan: last[keyPath: span], totalSpan: total,
            viewportSpan: viewportSpan, gap: gap
        )
    }
}
