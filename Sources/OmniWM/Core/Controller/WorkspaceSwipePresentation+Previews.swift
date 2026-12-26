// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    private var allPreviews: [WorkspaceSwipePreview] {
        Array(previews.values) + (unclaimedPreview.map { [$0] } ?? [])
    }

    private var hasPreviews: Bool {
        !previews.isEmpty || unclaimedPreview != nil
    }

    func cancelFlights(onDisplay displayId: CGDirectDisplayID, reason: String) {
        if chainMonitorId?.displayId == displayId { chainMonitorId = nil }
        if preparation?.monitor.displayId == displayId { preparation = nil }
        if pendingFlight?.preparation.monitor.displayId == displayId { pendingFlight = nil }
        for monitorId in Array(pendingSwitches.keys) where monitorId.displayId == displayId {
            dropPendingSwitch(on: monitorId)
        }
        for flight in Array(flights.values) where flight.preparation.monitor.displayId == displayId {
            cancel(flight, reason: reason, settlingFocus: false)
        }
        forgetNewestGesture(onDisplay: displayId)
        for monitorId in previews.keys where monitorId.displayId == displayId {
            previews.removeValue(forKey: monitorId)?.release()
            distantWarms[monitorId] = nil
        }
    }

    func windowRemoved(_ token: WindowToken) {
        for preview in allPreviews {
            preview.remove(token: token)
        }
    }

    func markWorkspacePreviewsDirty(workspaceId: WorkspaceDescriptor.ID?) {
        guard !allPreviews.isEmpty, let manager = controller?.workspaceManager else { return }
        guard let workspaceId else {
            preparation?.sourceIsStale = true
            for preview in allPreviews {
                preview.markAllDirty()
                preview.invalidateSourceSnapshot()
            }
            return
        }
        let handles = manager.entries(in: workspaceId).compactMap { manager.handle(for: $0.token) }
        for preview in allPreviews {
            preview.markDirty(handles: handles)
        }
        invalidateSourceSnapshots(showing: workspaceId, manager: manager)
    }

    func markWindowPreviewsDirty(_ windowId: Int) {
        guard hasPreviews, let manager = controller?.workspaceManager else { return }
        for preview in allPreviews {
            preview.markDirty(windowId: windowId)
        }
        guard let workspaceId = manager.entry(forWindowId: windowId)?.workspaceId else { return }
        invalidateSourceSnapshots(showing: workspaceId, manager: manager)
    }

    private func invalidateSourceSnapshots(showing workspaceId: WorkspaceDescriptor.ID, manager: WorkspaceManager) {
        if preparation?.source.id == workspaceId { preparation?.sourceIsStale = true }
        for (monitorId, preview) in previews
            where manager.activeWorkspaceOrFirst(on: monitorId)?.id == workspaceId
        {
            preview.invalidateSourceSnapshot()
        }
    }

    func invalidateBackdrops() {
        for preview in allPreviews {
            preview.invalidateBackdrop()
        }
    }

    func syncAvailability() {
        guard let controller else { return }
        controller.syncWorkspaceSlideIntentMonitor()
        let swipes = controller.settings.gestures.workspaceSwipeEnabled
        if !swipes { pendingFlight = nil }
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
        distantWarms.removeAll()
        unclaimedPreview = nil
    }

    func previewSurface(_ controller: WMController, for monitorId: Monitor.ID) -> WorkspaceSwipePreview {
        if let preview = previews[monitorId] { return preview }
        let preview = unclaimedPreview ?? previewFactory?(controller)
            ?? WorkspaceSwipePreview(
                ownedWindowRegistry: controller.ownedWindowRegistry,
                now: mediaTimeProvider
            )
        unclaimedPreview = nil
        preview.onWarmupFinished = { [weak self] in self?.scheduleDistantWarm(on: monitorId) }
        previews[monitorId] = preview
        return preview
    }

    func awaitPreview(_ preview: WorkspaceSwipePreview, for flight: Flight) {
        guard preview.isWarming || preview.sourceSnapshotTask != nil else {
            trace("fallback-preview-unavailable")
            return
        }
        pendingFlight = flight
        preview.onFrameAvailable = { [weak self, weak flight] in
            guard let self, let flight, pendingFlight === flight else { return }
            startPendingFlight(flight)
        }
    }

    private func startPendingFlight(_ flight: Flight) {
        let monitorId = flight.preparation.monitor.id
        guard let controller, controller.motionPolicy.animationsEnabled, flights[monitorId] == nil,
              let preview = previews[monitorId], currentPreparation()?.monitor.id == monitorId,
              participantsAreCurrent(flight)
        else {
            pendingFlight = nil
            return
        }
        guard show(preview, for: flight) else { return }
        startTracking(flight, after: nil, controller: controller)
    }

    func sample(_ flight: Flight, at timestamp: TimeInterval) {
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
    }

    func present(_ flight: Flight, at timestamp: TimeInterval) {
        guard timestamp.isFinite else { return }
        sample(flight, at: timestamp)
        guard flight.renderer == nil else { return }
        flight.needsPresentation = false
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
            velocity: flight.map { $0.motion.velocity(at: mediaTimeProvider()) },
            target: flight?.motion.target,
            flightSerial: flightSerial
        ))
    }
}
