// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    private var allPreviews: [WorkspaceSwipePreview] {
        Array(previews.values) + (unclaimedPreview.map { [$0] } ?? [])
    }

    func cancelFlights(onDisplay displayId: CGDirectDisplayID, reason: String) {
        if chainMonitorId?.displayId == displayId { chainMonitorId = nil }
        if preparation?.monitor.displayId == displayId { preparation = nil }
        for flight in Array(flights.values) where flight.preparation.monitor.displayId == displayId {
            cancel(flight, reason: reason, settlingFocus: false)
        }
        forgetNewestGesture(onDisplay: displayId)
        for monitorId in previews.keys where monitorId.displayId == displayId {
            previews.removeValue(forKey: monitorId)?.release()
        }
    }

    func windowRemoved(_ token: WindowToken) {
        for preview in allPreviews {
            preview.remove(token: token)
        }
    }

    func invalidateBackdrops() {
        for preview in allPreviews {
            preview.invalidateBackdrop()
        }
    }

    func syncAvailability() {
        guard let controller else { return }
        let swipes = controller.settings.gestures.workspaceSwipeEnabled
        let slides = controller.settings.slideWorkspaceSwitchesUntracked
        for flight in Array(flights.values) where !(flight.isKeyboard ? slides : swipes) {
            cancel(flight, reason: "disabled", settlingFocus: false)
        }
        if !swipes {
            stopPreparing()
        }
        guard !controller.motionPolicy.animationsEnabled || !(swipes || slides) else { return }
        cancelAll(reason: "disabled")
        guard !allPreviews.isEmpty else { return }
        for preview in allPreviews {
            preview.release()
        }
        previews.removeAll()
        unclaimedPreview = nil
    }

    func previewSurface(_ controller: WMController, for monitorId: Monitor.ID) -> WorkspaceSwipePreview {
        if let preview = previews[monitorId] { return preview }
        let preview = unclaimedPreview ?? previewFactory?(controller)
            ?? WorkspaceSwipePreview(ownedWindowRegistry: controller.ownedWindowRegistry)
        unclaimedPreview = nil
        previews[monitorId] = preview
        return preview
    }

    func present(_ flight: Flight, at timestamp: TimeInterval) {
        guard timestamp.isFinite else { return }
        let time = max(timestamp, flight.lastPresentTime)
        flight.progress = flight.motion.progress(at: time)
        flight.lastPresentTime = time
        if let carried = flight.carry?(time) {
            flight.carried = carried
        } else {
            flight.carried = .zero
            flight.carry = nil
        }
        previews[flight.preparation.monitor.id]?.update(
            sourceOffset: flight.offset(destination: false),
            destinationOffset: flight.offset(destination: true)
        )
    }

    func trace(_ action: String, progress: Double = 0, flightSerial: Int? = nil) {
        guard TrackpadScrollTrace.shared.isActive else { return }
        TrackpadScrollTrace.record(.workspacePresentation(
            renderer: "preview",
            action: action,
            progress: progress,
            velocity: flight?.motion.velocity(at: mediaTimeProvider()),
            target: flight?.motion.target,
            flightSerial: flightSerial
        ))
    }
}
