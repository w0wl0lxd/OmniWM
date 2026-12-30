// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension NiriLayoutEngine {
    func liveWindowPlaces(
        in columns: [NiriContainer],
        context: NiriInteractionContext
    ) -> [NodeId: CGRect] {
        var places: [NodeId: CGRect] = [:]
        for column in columns {
            let windows = projectedWindows(in: column, workspaceId: context.workspaceId)
            let tilesX = projectedTilesOrigin(displayMode: column.displayMode, visibleWindowCount: windows.count).x
            for span in liveWindowSpans(in: column, windows: windows, context: context) {
                places[span.window.id] = context.orientation == .horizontal
                    ? CGRect(x: tilesX, y: span.minY, width: 0, height: span.maxY - span.minY)
                    : CGRect(x: span.minY, y: 0, width: span.maxY - span.minY, height: 0)
            }
        }
        return places
    }

    func liveWindowFrame(
        of window: NiriWindow,
        in column: NiriContainer,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> CGRect? {
        let scale = displayScale(in: context.workspaceId)
        let strip = liveColumnStrip(context: context, state: state, pixelAlignedAt: scale)
        guard let placed = strip.first(where: { $0.column === column }),
              let place = liveWindowPlaces(in: [column], context: context)[window.id]
        else { return nil }
        let topBarReserve = tabHeightInset(for: column)
        let frame = context.orientation == .horizontal
            ? CGRect(x: placed.minX + place.minX, y: place.minY, width: placed.width - place.minX, height: place.height)
            : CGRect(x: place.minX, y: placed.minX, width: place.width, height: placed.width - topBarReserve)
        return frame.roundedToPhysicalPixels(scale: scale)
    }

    func animateLiveViewShift(_ shift: CGFloat, context: NiriInteractionContext, state: inout ViewportState) {
        guard abs(shift) > 0.001 else { return }
        state.animateToOffset(
            state.viewOffset + shift,
            motion: context.motion,
            scale: displayScale(in: context.workspaceId)
        )
    }

    func animateLiveWindow(
        _ window: NiriWindow,
        from previous: CGRect,
        to current: CGRect,
        leavingColumnVertically: Bool = false,
        context: NiriInteractionContext
    ) {
        let displacement = CGPoint(x: previous.minX - current.minX, y: previous.minY - current.minY)
        let heightDelta = previous.height - current.height
        let moves = abs(displacement.x) > 0.001 || abs(displacement.y) > 0.001
        let resizesHeight = previous.height > 0 && abs(heightDelta) > 0.5
        let widthDelta = previous.width - current.width
        let resizesWidth = context.orientation == .vertical && previous.width > 0 && abs(widthDelta) > 0.5
        guard moves || resizesHeight || resizesWidth else { return }
        let config = context.motion.scaled(windowMovementAnimationConfig)
        let refreshRate = displayRefreshRate(in: context.workspaceId)
        if moves {
            window.animateMoveFrom(
                displacement: displacement,
                leavingColumnIn: leavingColumnVertically ? context.orientation : nil,
                clock: animationClock,
                config: config,
                displayRefreshRate: refreshRate,
                animated: context.motion.animationsEnabled
            )
        }
        if resizesHeight {
            window.animateHeightFrom(
                delta: heightDelta,
                clock: animationClock,
                config: config,
                displayRefreshRate: refreshRate,
                animated: context.motion.animationsEnabled
            )
        }
        if resizesWidth {
            window.animateWidthFrom(
                delta: widthDelta,
                clock: animationClock,
                config: config,
                displayRefreshRate: refreshRate,
                animated: context.motion.animationsEnabled
            )
        }
    }
}
