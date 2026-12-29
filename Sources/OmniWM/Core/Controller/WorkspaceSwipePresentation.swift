// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class WorkspaceSwipePresentation {
    weak var refreshController: LayoutRefreshController?
    var preparation: Preparation?
    var flights: [Monitor.ID: Flight] = [:]
    var placementDeadlines: [ObjectIdentifier: Task<Void, Never>] = [:]
    weak var gestureFlight: Flight?
    private var pendingPreviewMonitorId: Monitor.ID?
    var chainMonitorId: Monitor.ID?
    var latestSerial = 0
    private(set) var latestGesture: (monitor: Monitor.ID, focusOrigin: ManagedFocusOrigin)? {
        didSet { deferredFocus = nil }
    }

    private(set) var focusGenerationAtGesture: UInt64?
    var focusOwed = false
    var deferredFocus: DeferredFocus?
    var pendingFlight: Flight? {
        didSet {
            if let oldValue { previews[oldValue.preparation.monitor.id]?.onFrameAvailable = nil }
        }
    }

    var previews: [Monitor.ID: WorkspaceSwipePreview] = [:]
    var unclaimedPreview: WorkspaceSwipePreview?
    let previewFactory: (@MainActor (WMController) -> WorkspaceSwipePreview)?
    let mediaTimeProvider: () -> TimeInterval
    var handoffWindowInfo: @MainActor (Set<UInt32>) async throws -> [UInt32: WindowServerInfo]? = {
        try await SkyLight.shared.queryWindowInfoDeferred(windowIds: $0)
    }

    var handoffSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var placementSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var warmSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var warmTask: Task<Void, Never>?
    var deferredWarms: [Monitor.ID: Int] = [:]
    var distantWarms: [Monitor.ID: DistantWarms] = [:]
    var pendingSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var pendingSwitches: [Monitor.ID: PendingSwitch] = [:] {
        didSet { controller?.hasPendingWorkspaceSlide = !pendingSwitches.isEmpty }
    }

    init(
        refreshController: LayoutRefreshController,
        previewSurface: WorkspaceSwipePreview? = nil,
        previewFactory: (@MainActor (WMController) -> WorkspaceSwipePreview)? = nil,
        mediaTimeProvider: @escaping () -> TimeInterval = CACurrentMediaTime
    ) {
        self.refreshController = refreshController
        unclaimedPreview = previewSurface
        self.previewFactory = previewFactory
        self.mediaTimeProvider = mediaTimeProvider
    }

    var controller: WMController? {
        refreshController?.controller
    }

    var flight: Flight? {
        gestureFlight.flatMap { isCurrent($0) ? $0 : nil }
    }

    var hasPresentation: Bool {
        !flights.isEmpty
    }

    var hasFlightInMotion: Bool {
        flights.values.contains { !$0.committing || !$0.motionFinished }
    }

    func hasDisplayWork(_ displayId: CGDirectDisplayID) -> Bool {
        flights.values.contains { hasDisplayWork($0, displayId) }
    }

    private func hasDisplayWork(_ flight: Flight, _ displayId: CGDirectDisplayID) -> Bool {
        flight.preparation.monitor.displayId == displayId
            && (!flight.committing || !flight.motionFinished)
            && (flight.motion.target != nil || flight.carry != nil || flight.tracksOnDisplayLink)
    }

    func prepare(monitorId: Monitor.ID, timestamp: TimeInterval, waitForDirection: Bool = false) -> Bool {
        settlePendingSwitches()
        gestureFlight = nil
        pendingPreviewMonitorId = nil
        guard let controller, controller.motionPolicy.animationsEnabled else { return false }
        let mediaTime = mediaTimeProvider()
        pendingFlight = nil
        let existing = flights[monitorId]
        if let existing, existing.committing || existing.motion.target == 1 {
            chainMonitorId = monitorId
            return false
        }
        chainMonitorId = nil
        if let existing, !existing.committing,
           existing.motion.target != nil, existing.motion.catchMotion(
               cumulativeUnits: 0, timestamp: timestamp,
               animationTime: max(mediaTime, existing.lastPresentTime)
           )
        {
            existing.renderer = nil
            existing.tracksOnDisplayLink = activateDisplayLink(for: existing)
            present(existing, at: mediaTime)
            existing.phase = .tracking
            gestureFlight = existing
            trace("caught", progress: existing.progress)
            return true
        }
        if let existing { cancel(existing, reason: "new-contact") }
        preparation = nil
        pendingPreviewMonitorId = monitorId
        if !waitForDirection { preparePreview() }
        return false
    }

    func preparePreview() {
        guard let monitorId = pendingPreviewMonitorId else { return }
        pendingPreviewMonitorId = nil
        guard let controller, controller.motionPolicy.animationsEnabled else { return }
        guard let preparation = makePreparation(monitorId: monitorId) else {
            stopPreparing()
            trace("fallback-geometry")
            return
        }
        prepareCapture(
            previewSurface(controller, for: monitorId), from: preparation,
            toward: (preparation.previous?.items ?? []) + (preparation.next?.items ?? [])
        )
    }

    private func prepareCapture(
        _ surface: WorkspaceSwipePreview, from preparation: Preparation,
        toward destination: [WorkspaceSwipePreview.Item]
    ) {
        self.preparation = preparation
        surface.captureSource(
            monitor: preparation.monitor, workingFrame: preparation.frame, sourceWorkspace: preparation.source.id,
            items: preparation.source.items, unplacedWindowIds: preparation.source.unplacedWindowIds
        )
        surface.warm(
            source: preparation.source.items, destination: destination,
            monitor: preparation.monitor, workingFrame: preparation.frame, sourceWorkspace: preparation.source.id
        )
    }

    @discardableResult
    func begin(
        axis: WorkspaceSwipeAxis, cumulative: Double, timestamp: TimeInterval,
        recognitionMovement: SwipeEvent? = nil
    ) -> Bool {
        pendingFlight = nil
        let requestTime = mediaTimeProvider()
        settlePendingSwitches()
        guard let controller, controller.motionPolicy.animationsEnabled else { return false }
        preparePreview()
        let (preparation, predecessor) = beginPreparation()
        guard let preparation,
              let isNext = TrackpadGestureIntent.isNextWorkspace(
                  axis: axis, displacement: cumulative, naturalDirection: controller.settings.gestures.invertDirection
              ),
              let destination = (isNext ? preparation.next : preparation.previous)
              ?? createdDestination(isNext: isNext, from: preparation),
              destination.id != preparation.source.id
        else {
            guard let predecessor else { return false }
            return refuseOrFallBack(from: predecessor, axis: axis, cumulative: cumulative)
        }
        let preview = previewSurface(controller, for: preparation.monitor.id)
        if let predecessor,
           let handled = handOff(
               from: predecessor, into: preparation, toward: destination, using: preview, swallowsGesture: true
           )
        {
            return handled
        }
        if self.preparation == nil, predecessor == nil {
            prepareCapture(preview, from: preparation, toward: destination.items)
        }
        let flight = Flight(
            preparation: preparation, destination: destination, axis: axis, cumulative: cumulative,
            isNext: isNext, timestamp: timestamp, recognitionMovement: recognitionMovement
        )
        flight.timing = WorkspaceSlideTiming(route: .swipe, requestedAt: requestTime)
        guard participantsAreCurrent(flight) else {
            if predecessor != nil { stopDetachedPreview(preview, displayId: preparation.monitor.displayId) }
            trace("fallback-participants")
            return false
        }
        guard predecessor != nil || show(preview, for: flight) else {
            awaitPreview(preview, for: flight)
            return false
        }
        startTracking(flight, after: predecessor, controller: controller)
        return true
    }

    func startTracking(_ flight: Flight, after predecessor: Flight?, controller: WMController) {
        install(flight, after: predecessor)
        flight.tracksOnDisplayLink = predecessor != nil || activateDisplayLink(for: flight)
        controller.surfaceReconciler.reconcileWorkspacePresentationNow()
        present(flight, at: mediaTimeProvider())
    }

    @discardableResult
    func update(cumulative: Double, timestamp: TimeInterval) -> Bool {
        if let pendingFlight {
            pendingFlight.motion.update(cumulativeUnits: cumulative * pendingFlight.inputSign, timestamp: timestamp)
            return false
        }
        guard let flight, !flight.committing, flight.motion.target == nil else { return false }
        guard participantsAreCurrent(flight), controller?.motionPolicy.animationsEnabled == true else {
            cancel(flight, reason: "invalidated")
            return true
        }
        flight.motion.update(cumulativeUnits: cumulative * flight.inputSign, timestamp: timestamp)
        if flight.tracksOnDisplayLink {
            sample(flight, at: mediaTimeProvider())
            flight.needsPresentation = true
        } else {
            present(flight, at: mediaTimeProvider())
        }
        return true
    }

    @discardableResult
    func release(timestamp: TimeInterval, allowFlick: Bool) -> Bool {
        pendingFlight = nil
        guard let flight, !flight.committing else { return false }
        let start = max(mediaTimeProvider(), flight.lastPresentTime)
        guard flight.motion.release(
            timestamp: timestamp, allowFlick: allowFlick, animationTime: start,
            motion: controller?.motionPolicy.snapshot() ?? .enabled,
            travelPixels: flight.travelPixels
        ) else {
            cancel(flight, reason: "invalid-release")
            return true
        }
        flight.phase = .settling
        flight.lastPresentTime = start
        if !activateDisplayLink(for: flight) {
            cancel(flight, reason: "display-link-unavailable")
            return true
        }
        startRenderer(for: flight, at: start)
        if flight.motion.target == 1,
           previews[flight.preparation.monitor.id]?.isVisible == true
        {
            commit(flight)
            guard isCurrent(flight), flight.committing else { return true }
        }
        return true
    }

    func noteNewestGesture(on monitorId: Monitor.ID, origin: ManagedFocusOrigin = .keyboardOrProgrammatic) {
        latestSerial += 1
        latestGesture = (monitorId, origin)
        focusGenerationAtGesture = controller?.intentLedger.focusIssuanceGeneration
    }

    func tick(displayId: CGDirectDisplayID, timestamp: TimeInterval, frameInterval: TimeInterval? = nil) {
        guard let flight = flights[Monitor.ID(displayId: displayId)],
              hasDisplayWork(flight, displayId)
        else { return }
        guard participantsAreCurrent(flight), controller?.motionPolicy.animationsEnabled == true else {
            cancel(flight, reason: "invalidated")
            return
        }
        guard flight.motion.target != nil || flight.carry != nil || flight.needsPresentation else { return }
        flight.timing?.noteMainThreadTick(at: mediaTimeProvider())
        present(flight, at: timestamp)
        if !flight.committing, flight.motion.target == 1,
           previews[flight.preparation.monitor.id]?.isVisible == true
        {
            commit(flight)
            guard isCurrent(flight), flight.committing else { return }
        }
        if flight.carry == nil, flight.motion.isComplete(at: timestamp) {
            flight.timing?.motionEndedAt = flight.renderer?.endTime ?? timestamp
            if flight.committing {
                finishSettlingMotion(flight)
            } else if flight.motion.target == 1 {
                flight.motionFinished = true
                commit(flight)
            } else {
                cancel(flight, reason: "cancelled")
            }
        }
    }

    func stopPreparing(warm: Bool = false) {
        if controller?.isLockScreenActive == true, !flights.isEmpty {
            cancelAll(reason: "lock-screen")
            return
        }
        pendingPreviewMonitorId = nil
        chainMonitorId = nil
        pendingFlight = nil
        guard flight == nil else { return }
        let wasPreparing = preparation != nil
        preparation = nil
        if !warm || wasPreparing {
            for (monitorId, preview) in previews
                where flights[monitorId] == nil && pendingSwitches[monitorId] == nil
            {
                preview.stop()
            }
        }
        if warm {
            refreshController?.collectUnusedWorkspacesIfIdle()
            if wasPreparing { warmPreviews() }
        }
    }
}

extension WorkspaceSwipePresentation {
    func otherGestureRecognized(on monitorId: Monitor.ID) {
        noteNewestGesture(on: monitorId)
        guard chainMonitorId == nil else {
            chainMonitorId = nil
            return
        }
        if let flight, flight.committing || flight.motion.target != nil {
            gestureFlight = nil
            stopPreparing()
            return
        }
        cancel(reason: "other-gesture")
    }

    func noteSwitchWithoutPresentation(on id: Monitor.ID, focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic) {
        if pendingFlight?.preparation.monitor.id == id { pendingFlight = nil }
        noteNewestGesture(on: id, origin: focusOrigin)
    }

    func forgetNewestGesture(onDisplay displayId: CGDirectDisplayID) {
        guard latestGesture?.monitor.displayId == displayId else { return }
        let survivor = flights.values.max { $0.serial < $1.serial }
        latestGesture = survivor.map { ($0.preparation.monitor.id, .keyboardOrProgrammatic) }
        focusGenerationAtGesture = controller?.intentLedger.focusIssuanceGeneration
        if let survivor { latestSerial = survivor.serial }
    }

    func activateDisplayLink(for flight: Flight) -> Bool {
        if refreshController?
            .displayLinkActivationForTests?(flight.preparation.monitor.displayId) == true { return true }
        guard let link = refreshController?.getOrCreateDisplayLink(for: flight.preparation.monitor.displayId) else {
            return false
        }
        link.add(to: .main, forMode: .common)
        return true
    }

    func beginPreparation() -> (Preparation?, predecessor: Flight?) {
        guard let chainMonitorId else { return (currentPreparation(), nil) }
        self.chainMonitorId = nil
        if let existing = flights[chainMonitorId] {
            return (makePreparation(monitorId: chainMonitorId, chainedSource: existing.destination), existing)
        }
        return (currentPreparation() ?? makePreparation(monitorId: chainMonitorId), nil)
    }
}
