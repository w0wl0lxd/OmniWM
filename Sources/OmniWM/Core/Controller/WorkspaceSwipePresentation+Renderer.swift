// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import QuartzCore

extension WorkspaceSwipePresentation {
    func frameDuration(on monitor: Monitor) -> TimeInterval {
        let rate = refreshController?.layoutState.refreshRateByDisplay[monitor.displayId] ?? 120
        return 1 / max(60, rate)
    }

    func notePanelOrdered(for flight: Flight) {
        let preparation = flight.preparation
        guard let preview = previews[preparation.monitor.id] else { return }
        flight.timing?.serial = flight.serial
        flight.timing?.displayId = preparation.monitor.displayId
        flight.timing?.chained = flight.chained
        if preview.isVisible { flight.timing?.panelOrderedAt = mediaTimeProvider() }
        let source = preview.pictureStats(for: preparation.source.items, source: true)
        let destination = preview.pictureStats(for: flight.destination.items, source: false)
        flight.timing?.sourcePictures = source
        flight.timing?.destinationPictures = destination
        flight.timing?.outcome = source.missing + destination.missing > 0 ? .placeholder : .slide
    }

    func startRenderer(for flight: Flight, at start: TimeInterval) {
        let monitor = flight.preparation.monitor
        guard let preview = previews[monitor.id], let target = flight.motion.target else { return }
        let renderer = WorkspaceSwipeSlideAnimator(
            motion: flight.motion, travel: flight.travel, scale: monitor.backingScale,
            carrying: flight.carry == nil ? nil : flight.inheritedRenderer
        )
        flight.renderer = renderer
        flight.timing?.beganAt = start
        let travel = renderer.travel
        preview.update(
            sourceOffset: target == 1 ? travel : .zero,
            destinationOffset: target == 1 ? .zero : CGVector(dx: -travel.dx, dy: -travel.dy),
            animation: renderer
        )
        CATransaction.flush()
        flight.timing?.flushedAt = mediaTimeProvider()
    }
}
