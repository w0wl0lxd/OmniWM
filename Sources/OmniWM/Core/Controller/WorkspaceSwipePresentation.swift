// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class WorkspaceSwipePresentation {
    weak var refreshController: LayoutRefreshController?
    var preparation: Preparation?
    private(set) var flights: [Monitor.ID: Flight] = [:]
    private(set) var placementDeadlines: [ObjectIdentifier: Task<Void, Never>] = [:]
    private weak var gestureFlight: Flight?
    private var pendingPreviewMonitorId: Monitor.ID?
    var chainMonitorId: Monitor.ID?
    private var latestSerial = 0
    private(set) var latestGesture: (monitor: Monitor.ID, focusOrigin: ManagedFocusOrigin)? {
        didSet { deferredFocus = nil }
    }

    private(set) var focusGenerationAtGesture: UInt64?
    private var focusOwed = false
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
            existing.tracksOnDisplayLink = true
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

    func activateDisplayLink(for flight: Flight) -> Bool {
        if refreshController?
            .displayLinkActivationForTests?(flight.preparation.monitor.displayId) == true { return true }
        guard let link = refreshController?.getOrCreateDisplayLink(for: flight.preparation.monitor.displayId) else {
            return false
        }
        link.add(to: .main, forMode: .common)
        return true
    }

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

    private func noteNewestGesture(on monitorId: Monitor.ID, origin: ManagedFocusOrigin = .keyboardOrProgrammatic) {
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
    private func beginPreparation() -> (Preparation?, predecessor: Flight?) {
        guard let chainMonitorId else { return (currentPreparation(), nil) }
        self.chainMonitorId = nil
        if let existing = flights[chainMonitorId] {
            return (makePreparation(monitorId: chainMonitorId, chainedSource: existing.destination), existing)
        }
        return (currentPreparation() ?? makePreparation(monitorId: chainMonitorId), nil)
    }

    func show(_ preview: WorkspaceSwipePreview, for flight: Flight) -> Bool {
        let preparation = flight.preparation
        guard preview.begin(
            source: preparation.source.items,
            destination: flight.destination.items,
            monitor: preparation.monitor,
            workingFrame: preparation.frame,
            sourceWorkspace: preparation.source.id,
            awaitsOutdatedDestination: !flight.isKeyboard, allowsPlaceholders: flight.isKeyboard
        ) else { return false }
        if !flight.isKeyboard { preview.startPresentationCaptures() }
        return true
    }

    func install(_ flight: Flight, after predecessor: Flight?, tracksGesture: Bool = true) {
        let monitor = flight.preparation.monitor
        if pendingFlight?.preparation.monitor.id == monitor.id { pendingFlight = nil }
        if let controller, controller.settings.workspaces.focusBorderFadeIn {
            controller.surfaceReconciler.cancelWorkspaceBorderFade()
        }
        if predecessor == nil { stopCompetingAnimations(on: monitor) }
        if let predecessor {
            flight.chained = true
            if predecessor.axis == flight.axis {
                flight.lastPresentTime = predecessor.lastPresentTime
                flight.carry = { predecessor.residual(at: $0) }
                flight.inheritedRenderer = predecessor.renderer
            }
            _ = activateDisplayLink(for: flight)
        }
        noteNewestGesture(on: monitor.id)
        flight.serial = latestSerial
        notePanelOrdered(for: flight)
        flights[monitor.id] = flight
        if tracksGesture { gestureFlight = flight }
        if predecessor != nil { stopCompetingAnimations(on: monitor) }
        trace(predecessor == nil ? "began" : "chained", flightSerial: flight.serial)
    }

    private func stopCompetingAnimations(on monitor: Monitor) {
        refreshController?.stopScrollAnimation(for: monitor.displayId)
        refreshController?.stopDwindleAnimation(for: monitor.displayId)
    }

    func cancel(reason: String) {
        guard let flight else {
            stopPreparing()
            return
        }
        cancel(flight, reason: reason)
    }

    func cancelAll(reason: String) {
        focusOwed = false
        deferredFocus = nil
        for monitorId in Array(pendingSwitches.keys) {
            dropPendingSwitch(on: monitorId)
        }
        for flight in Array(flights.values) {
            cancel(flight, reason: reason, settlingFocus: false)
        }
        stopPreparing()
    }

    func cancel(
        _ flight: Flight, reason: String, keepingPreview: Bool = false, keepingDisplayLink: Bool = false,
        settlingFocus: Bool = true
    ) {
        let monitorId = flight.preparation.monitor.id
        guard flights[monitorId] === flight else { return }
        flights[monitorId] = nil
        placementDeadlines.removeValue(forKey: ObjectIdentifier(flight))?.cancel()
        flight.handoff?.cancel()
        flight.settlement?.onChange = nil
        controller?.axManager.workspaceFrameSettlements.removeAll { $0 === flight.settlement }
        if !keepingPreview { previews[monitorId]?.stop() }
        flight.timing?.ending = .init(reason: reason)
        if !keepingPreview { flight.timing?.panelRemovedAt = mediaTimeProvider() }
        flight.timing?.emit()
        if preparation?.monitor.id == monitorId { preparation = nil }
        trace(reason, progress: flight.progress, flightSerial: flight.serial)
        controller?.surfaceReconciler.noteWorldChanged()
        if !keepingDisplayLink {
            refreshController?.stopDisplayLinkIfIdle(for: flight.preparation.monitor.displayId)
        }
        if settlingFocus, flight.serial == latestSerial, !flight.committing, reason != "chained",
           focusOwed || flights.values.contains(where: { $0.preparation.monitor.id != monitorId })
        {
            focusOwed = false
            settleOwedFocus(on: flight.preparation.monitor, ifStillShowing: flight.preparation.source.id)
        }
        if ["completed", "placement-failed", "placement-timeout", "handoff-unconfirmed", "cancelled"].contains(reason) {
            refreshController?.collectUnusedWorkspacesIfIdle()
            if flight.committing {
                previews[monitorId]?.markDirty(handles: flight.preparation.source.items.map(\.handle))
            }
            warmPreviews()
        }
    }

    func checkSettlement() {
        for flight in Array(flights.values) {
            guard flight.committing, let settlement = flight.settlement, settlement.isSettled else { continue }
            if settlement.tokens.contains(where: {
                refreshController?.hasPendingRevealTransaction(for: $0.windowId) == true
            }) { continue }
            confirmHandoff(flight)
        }
    }

    func didSubmitPlacement() {
        guard let flight else { return }
        didSubmitPlacement(flight)
    }

    func didSubmitPlacement(_ flight: Flight) {
        guard isCurrent(flight), flight.committing else { return }
        flight.timing?.placementSubmittedAt = mediaTimeProvider()
        flight.settlement?.seal()
    }

    private func armPlacementDeadline(for flight: Flight) {
        let flightId = ObjectIdentifier(flight)
        placementDeadlines.removeValue(forKey: flightId)?.cancel()
        placementDeadlines[flightId] = Task { [weak self, weak flight] in
            guard let duration = self?.revealDelay(for: flight) else { return }
            do { try await self?.placementSleep(duration) } catch { return }
            guard !Task.isCancelled else { return }
            guard let self, let flight, isCurrent(flight), flight.phase == .waitingForPlacement else { return }
            cancel(flight, reason: "placement-timeout")
        }
    }

    func cancelPlacementDeadline(for flight: Flight) {
        placementDeadlines.removeValue(forKey: ObjectIdentifier(flight))?.cancel()
    }

    func commit(_ flight: Flight) {
        let monitor = flight.preparation.monitor
        guard let controller, let refreshController,
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == flight.preparation.source.id
        else {
            cancel(flight, reason: "superseded")
            return
        }
        if controller.isLockScreenActive {
            cancel(flight, reason: "lock-screen", settlingFocus: false)
            return
        }
        let takesFocus = flight.serial == latestSerial || latestGesture?.monitor == monitor.id
        flight.phase = .committing
        flight.timing?.commitStartedAt = mediaTimeProvider()
        defer { flight.timing?.commitEndedAt = mediaTimeProvider() }
        previews[monitor.id]?.freezeSource()
        previews[monitor.id]?.markDirty(handles: flight.preparation.source.items.map(\.handle))
        let settlement =
            AXFrameSettlement(tokens: Set(controller.workspaceManager.entries(in: flight.destination.id).map(\.token)))
        flight.settlement = settlement
        settlement.onChange = { [weak self] in self?.checkSettlement() }
        controller.axManager.workspaceFrameSettlements.append(settlement)
        controller.workspaceNavigationHandler.saveNiriViewportState(for: flight.preparation.source.id)
        guard controller.workspaceManager.setActiveWorkspace(
            flight.destination.id, on: monitor.id, updateInteractionMonitor: takesFocus
        ) else {
            flight.phase = .settling
            cancel(flight, reason: "commit-failed")
            return
        }
        trace(takesFocus ? "committed" : "committed-background", progress: flight.progress, flightSerial: flight.serial)
        dispatchCommittedPlacement(
            for: flight, on: monitor, takesFocus: takesFocus, controller: controller,
            refreshController: refreshController
        )
        guard isCurrent(flight) else { return }
        flight.phase = .waitingForPlacement
        if flight.handoff == nil { armPlacementDeadline(for: flight) }
        refreshController.stopDisplayLinkIfIdle(for: monitor.displayId)
    }

    private func dispatchCommittedPlacement(
        for flight: Flight,
        on monitor: Monitor,
        takesFocus: Bool,
        controller: WMController,
        refreshController: LayoutRefreshController
    ) {
        let placementSubmitted: LayoutRefreshController.PostLayoutAction = { [weak self, weak flight] in
            guard let self, let flight else { return }
            didSubmitPlacement(flight)
        }
        let placementInvalidated: LayoutRefreshController.PostLayoutAction = { [weak self, weak flight] in
            guard let self, let flight, isCurrent(flight) else { return }
            cancel(flight, reason: "placement-invalidated")
        }
        if takesFocus {
            focusOwed = false
            controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
                targetWorkspaceId: flight.destination.id, monitor: monitor, startScrollAnimation: false,
                focusOrigin: flight.isKeyboard ? flight.focusOrigin : .keyboardOrProgrammatic,
                placementSubmitted: placementSubmitted, placementInvalidated: placementInvalidated,
                tracePreview: tracePreview(for: flight), keyboardFlight: flight.isKeyboard ? .init(flight) : nil
            )
            return
        }
        focusOwed = flights.values.contains { $0.serial > flight.serial }
        refreshController.stopScrollAnimation(for: monitor.displayId)
        refreshController.commitWorkspaceTransition(
            postLayout: placementSubmitted,
            postLayoutInvalidated: backgroundInvalidation(consume placementInvalidated, for: flight)
        )
        if !focusOwed { keepFocusOffHiddenWorkspace(flight.preparation.source.id) }
    }

    func ownsKeyboardFocus(_ target: RefreshPostLayoutAction.KeyboardFocusTarget) -> Bool {
        guard let flight = flights[target.monitorId], ObjectIdentifier(flight) == target.flight,
              flight.isKeyboard, flight.committing
        else { return false }
        return flight.serial == latestSerial || latestGesture?.monitor == target.monitorId
    }

    private func tracePreview(for flight: Flight) -> WorkspacePostLayoutTrace.Preview? {
        guard FrameEffectTraceContext.captureSessionGeneration != 0 else { return nil }
        return .init(serial: flight.serial, route: flight.isKeyboard ? .keyboardPreview : .gesturePreview)
    }

    private func backgroundInvalidation(
        _ action: consuming @escaping LayoutRefreshController.PostLayoutAction,
        for flight: Flight
    ) -> LayoutRefreshController.PostLayoutAction {
        guard let preview = tracePreview(for: flight) else { return consume action }
        return WorkspacePostLayoutTrace.observeInvalidation(
            consume action,
            transition: .init(
                destination: flight.destination.id,
                target: nil,
                preview: preview,
                hasPlacementCallback: true
            ),
            generation: FrameEffectTraceContext.captureSessionGeneration
        )
    }

    private func keepFocusOffHiddenWorkspace(_ workspaceId: WorkspaceDescriptor.ID) {
        guard let controller, let monitorId = latestGesture?.monitor,
              let monitor = controller.workspaceManager.monitor(byId: monitorId),
              let token = controller.workspaceManager.nativeManagedFocusToken,
              controller.workspaceManager.entry(for: token)?.workspaceId == workspaceId
        else { return }
        settleOwedFocus(on: monitor)
    }
}
