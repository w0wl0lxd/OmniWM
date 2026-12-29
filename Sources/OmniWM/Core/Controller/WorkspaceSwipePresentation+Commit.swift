// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

extension WorkspaceSwipePresentation {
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
