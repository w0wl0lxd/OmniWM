// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    func handleDisplayLinkFired(
        _ displayLink: CADisplayLink,
        hintedDisplayId: CGDirectDisplayID? = nil
    ) {
        let entryTime = CACurrentMediaTime()
        guard let displayId = activeDisplayId(for: displayLink, hintedDisplayId: hintedDisplayId) else { return }

        let traceActive = AnimationTickTrace.shared.isActive
        let traceOrigin = traceActive
            ? FrameEffectTraceContext.makeDisplayTickOrigin(displayId: displayId)
            : .none
        let previousTraceOrigin = traceActive
            ? FrameEffectTraceContext.install(traceOrigin)
            : .none
        defer {
            if traceActive {
                FrameEffectTraceContext.restore(previousTraceOrigin)
            }
        }
        let previousTickTimestamp = layoutState.lastTickTimestampByDisplay
            .updateValue(displayLink.timestamp, forKey: displayId)
        let intervalMs = previousTickTimestamp.map { (displayLink.timestamp - $0) * 1000 } ?? 0
        let phaseTiming = applyDisplayAnimationTick(displayLink, displayId: displayId, traceActive: traceActive)
        let animationApplyEndTime = traceActive ? CACurrentMediaTime() : 0
        stopDisplayLinkIfIdle(for: displayId)
        let idleStopEndTime = traceActive ? CACurrentMediaTime() : 0
        auditParkVisibility(displayId: displayId)

        let completionTime = CACurrentMediaTime()
        let timing = DisplayTickTiming(
            intervalMs: intervalMs,
            expectedMs: displayLink.duration * 1000,
            workMs: (completionTime - entryTime) * 1000,
            entrySlackMs: (displayLink.targetTimestamp - entryTime) * 1000,
            completionSlackMs: (displayLink.targetTimestamp - completionTime) * 1000
        )
        let classification = displayTickMetrics.record(timing, hasPreviousTick: previousTickTimestamp != nil)

        guard traceActive else { return }
        AnimationTickTrace.shared.record(
            AnimationTickTrace.Record(
                mediaTime: completionTime,
                effectId: traceOrigin.effectId,
                displayId: displayId,
                timing: timing,
                scrollMs: (phaseTiming.scrollEndTime - entryTime) * 1000,
                dwindleMs: (phaseTiming.dwindleEndTime - phaseTiming.scrollEndTime) * 1000,
                reconcileMs: (completionTime - phaseTiming.dwindleEndTime) * 1000,
                surfaceMs: (phaseTiming.surfaceEndTime - phaseTiming.dwindleEndTime) * 1000,
                transactionScopeMs: (animationApplyEndTime - phaseTiming.surfaceEndTime) * 1000,
                idleStopMs: (idleStopEndTime - animationApplyEndTime) * 1000,
                parkAuditMs: (completionTime - idleStopEndTime) * 1000,
                classification: classification
            )
        )
    }

    func frameAnimationDisplay(
        on displayId: CGDirectDisplayID,
        in workspaceId: WorkspaceDescriptor.ID?,
        isAnimationTick: Bool
    ) -> CGDirectDisplayID? {
        guard layoutState.displayLinksByDisplay.index(forKey: displayId) != nil else { return nil }
        if isAnimationTick { return displayId }
        guard let workspaceId, niriHandler.scrollAnimationByDisplay[displayId] == workspaceId,
              controller?.workspaceManager.animationDriver.hasMotion(in: workspaceId) == true
        else { return nil }
        return displayId
    }

    func startScrollAnimation(for workspaceId: WorkspaceDescriptor.ID, forGesture: Bool = false) {
        guard forGesture || controller?.motionPolicy.animationsEnabled != false else { return }
        guard let controller else { return }
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId),
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == workspaceId
        else {
            niriHandler.cancelActiveAnimations(for: workspaceId)
            return
        }
        let targetDisplayId = monitor.displayId

        let registrationChanged = niriHandler.registerScrollAnimation(workspaceId, on: targetDisplayId)
        if displayLinkActivationForTests?(targetDisplayId) == true {
            return
        }
        if !registrationChanged, layoutState.displayLinksByDisplay[targetDisplayId] != nil {
            return
        }
        guard let displayLink = getOrCreateDisplayLink(for: targetDisplayId) else {
            niriHandler.cancelAnimationMotion(for: workspaceId, gestureDisposition: .settleLiveOffset)
            niriHandler.scrollAnimationByDisplay.removeValue(forKey: targetDisplayId)
            return
        }
        displayLink.add(to: .main, forMode: .common)
    }

    func stopScrollAnimation(for displayId: CGDirectDisplayID) {
        if let workspaceId = niriHandler.scrollAnimationByDisplay[displayId] {
            niriHandler.terminateViewportGesture(
                for: workspaceId,
                disposition: .settleLiveOffset
            )
            controller?.mouseEventHandler.finishInterruptedLiveStackDrop(in: workspaceId, whileSettling: true)
        }
        niriHandler.scrollAnimationByDisplay.removeValue(forKey: displayId)
        stopDisplayLinkIfIdle(for: displayId)
    }

    func acceptDwindleAnimationTarget(
        _ disposition: DwindleAnimationTargetDisposition,
        workspaceId: WorkspaceDescriptor.ID,
        displayId: CGDirectDisplayID,
        plannedSeq: UInt64
    ) {
        let detachedDisplayIds = dwindleHandler.acceptAnimationTarget(
            disposition,
            workspaceId: workspaceId,
            displayId: displayId,
            plannedSeq: plannedSeq
        )
        for detachedDisplayId in detachedDisplayIds {
            stopDisplayLinkIfIdle(for: detachedDisplayId)
        }
    }

    func suspendStaleDwindleAnimation(
        workspaceId: WorkspaceDescriptor.ID,
        displayId: CGDirectDisplayID
    ) {
        let shouldRequestRelayout = dwindleHandler.suspendStaleAnimation(
            workspaceId: workspaceId,
            displayId: displayId
        )
        stopDisplayLinkIfIdle(for: displayId)
        guard shouldRequestRelayout else { return }
        requestRelayout(
            reason: .staleLayoutPlan,
            affectedWorkspaceIds: [workspaceId]
        )
    }

    func startDwindleAnimation(for workspaceId: WorkspaceDescriptor.ID, monitor: Monitor) {
        guard let controller else { return }
        let targetDisplayId = monitor.displayId
        guard controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == workspaceId else {
            for displayId in dwindleHandler.animationDisplayIds(for: workspaceId) {
                stopDwindleAnimation(for: displayId)
            }
            controller.dwindleEngine?.cancelAnimations(in: workspaceId)
            return
        }
        guard controller.motionPolicy.animationsEnabled else {
            stopDwindleAnimation(for: targetDisplayId)
            return
        }
        guard dwindleHandler.animationSessionByDisplay[targetDisplayId]?.workspaceId == workspaceId else {
            stopDwindleAnimation(for: targetDisplayId)
            controller.dwindleEngine?.cancelAnimations(in: workspaceId)
            return
        }

        let registrationChanged = dwindleHandler.registerDwindleAnimation(
            workspaceId,
            monitor: monitor,
            on: targetDisplayId
        )
        if displayLinkActivationForTests?(targetDisplayId) == true {
            return
        }
        if !registrationChanged, layoutState.displayLinksByDisplay[targetDisplayId] != nil {
            return
        }

        if let displayLink = getOrCreateDisplayLink(for: targetDisplayId) {
            displayLink.add(to: .main, forMode: .common)
        } else {
            stopDwindleAnimation(for: targetDisplayId)
        }
    }

    func stopDwindleAnimation(for displayId: CGDirectDisplayID) {
        for workspaceId in dwindleHandler.removeAnimationState(for: displayId) {
            controller?.dwindleEngine?.cancelAnimations(in: workspaceId)
        }
        stopDisplayLinkIfIdle(for: displayId)
    }

    func stopAllDwindleAnimations() {
        let removed = dwindleHandler.removeAllAnimationState()
        for workspaceId in removed.workspaceIds {
            controller?.dwindleEngine?.cancelAnimations(in: workspaceId)
        }
        for displayId in removed.displayIds {
            stopDisplayLinkIfIdle(for: displayId)
        }
    }

    func hasDwindleAnimationRunning(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        dwindleHandler.hasDwindleAnimationRunning(in: workspaceId)
    }

    func resetDisplayLinkAndAnimationState() {
        if layoutState.modifierResizeDisplayId != nil {
            controller?.mouseEventHandler.cancelModifierMouseResize(settles: false)
        }
        let niriWorkspaceIds = Set(niriHandler.scrollAnimationByDisplay.values)
        let removedDwindleState = dwindleHandler.removeAllAnimationState()
        for workspaceId in niriWorkspaceIds {
            niriHandler.cancelAnimationMotion(
                for: workspaceId,
                gestureDisposition: .settleLiveOffsetWithoutRelayout
            )
        }
        for displayId in Array(layoutState.displayLinksByDisplay.keys) {
            invalidateDisplayLink(for: displayId, reason: .reset)
        }
        niriHandler.scrollAnimationByDisplay.removeAll()
        for workspaceId in removedDwindleState.workspaceIds {
            controller?.dwindleEngine?.cancelAnimations(in: workspaceId)
        }
    }

    func stopDisplayLinkIfIdle(
        for displayId: CGDirectDisplayID,
        reason: DisplayLinkStopReason = .idle
    ) {
        if layoutState.modifierResizeDisplayId != displayId,
           niriHandler.scrollAnimationByDisplay[displayId] == nil,
           !workspaceSwipe.hasDisplayWork(displayId),
           dwindleHandler.dwindleAnimationByDisplay[displayId] == nil
        {
            invalidateDisplayLink(for: displayId, reason: reason)
            scheduleTrailingParkAudits(displayId: displayId)
        }
    }

    func invalidateDisplayLink(
        for displayId: CGDirectDisplayID,
        reason: DisplayLinkStopReason
    ) {
        guard let link = layoutState.displayLinksByDisplay.removeValue(forKey: displayId) else { return }
        link.invalidate()
        for context in AppAXContextRegistry.contexts.values {
            context.endAnimation(on: displayId)
        }
        layoutState.lastTickTimestampByDisplay.removeValue(forKey: displayId)
        performanceCounters?.displayLinksInvalidated &+= 1
        performanceCounters?.activeDisplayLinks = layoutState.displayLinksByDisplay.count
        switch reason {
        case .idle:
            performanceCounters?.displayLinkIdleStops &+= 1
        case .noWork:
            performanceCounters?.displayLinkNoWorkStops &+= 1
        case .monitorDisconnect:
            performanceCounters?.displayLinkMonitorDisconnectStops &+= 1
        case .reset:
            performanceCounters?.displayLinkResetStops &+= 1
        }
    }

    private func hasPendingModifierResizeWork(for displayId: CGDirectDisplayID) -> Bool {
        guard layoutState.modifierResizeDisplayId == displayId else { return false }
        if controller?.mouseEventHandler.state.modifierMouseResize?.monitorId.displayId == displayId,
           controller?.mouseEventHandler.state.modifierMouseResize?.pendingLocation != nil
        {
            return true
        }
        pauseModifierResizeDisplayLinkIfIdle(on: displayId)
        return false
    }

    private func pauseModifierResizeDisplayLinkIfIdle(on displayId: CGDirectDisplayID) {
        guard layoutState.modifierResizeDisplayId == displayId else { return }
        if controller?.mouseEventHandler.state.modifierMouseResize?.monitorId.displayId == displayId {
            guard controller?.mouseEventHandler.state.modifierMouseResize?.pendingLocation == nil else { return }
            controller?.mouseEventHandler.state.modifierMouseResize?.hasDisplayLink = false
        }
        layoutState.modifierResizeDisplayId = nil
    }

    private func hasDisplayLinkWork(for displayId: CGDirectDisplayID) -> Bool {
        hasPendingModifierResizeWork(for: displayId) || hasDisplayAnimationWork(for: displayId)
    }

    func hasDisplayAnimationWork(for displayId: CGDirectDisplayID) -> Bool {
        workspaceSwipe.hasDisplayWork(displayId)
            || niriHandler.scrollAnimationByDisplay[displayId] != nil
            || dwindleHandler.dwindleAnimationByDisplay[displayId] != nil
    }

    var hasAnimationInMotion: Bool {
        workspaceSwipe.hasFlightInMotion
            || !niriHandler.scrollAnimationByDisplay.isEmpty
            || !dwindleHandler.dwindleAnimationByDisplay.isEmpty
    }

    func startModifierResizeDisplayLink(on displayId: CGDirectDisplayID) -> Bool {
        if displayLinkActivationForTests?(displayId) == true || layoutState.displayLinksByDisplay[displayId] != nil {
            layoutState.modifierResizeDisplayId = displayId
            return true
        }
        guard let displayLink = getOrCreateDisplayLink(for: displayId) else { return false }
        layoutState.modifierResizeDisplayId = displayId
        displayLink.add(to: .main, forMode: .common)
        return true
    }

    func stopModifierResizeDisplayLink(on displayId: CGDirectDisplayID) {
        guard layoutState.modifierResizeDisplayId == displayId else { return }
        layoutState.modifierResizeDisplayId = nil
        stopDisplayLinkIfIdle(for: displayId)
    }

    private func scheduleTrailingParkAudits(displayId: CGDirectDisplayID) {
        guard ParkVisibilityAudit.shared.isActive else { return }
        layoutState.trailingAuditTask?.cancel()
        layoutState.trailingAuditTask = Task { @MainActor [weak self] in
            for _ in 0 ..< 30 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                self.auditParkVisibility(displayId: displayId)
            }
        }
    }

    struct DisplayAnimationPhaseTiming {
        let scrollEndTime: CFTimeInterval
        let dwindleEndTime: CFTimeInterval
        let surfaceEndTime: CFTimeInterval
    }

    // A tick that runs after its target would draw a moment that has already passed.
    static func tickSampleTime(target: CFTimeInterval, now: CFTimeInterval) -> CFTimeInterval {
        max(target, now)
    }

    private func applyDisplayAnimationTick(
        _ displayLink: CADisplayLink,
        displayId: CGDirectDisplayID,
        traceActive: Bool
    ) -> DisplayAnimationPhaseTiming {
        applyDisplayAnimationTick(
            target: displayLink.targetTimestamp,
            frameInterval: displayLink.targetTimestamp - displayLink.timestamp,
            displayId: displayId,
            traceActive: traceActive
        )
    }

    @inline(__always)
    private func tickModifierResizeIfNeeded(
        on displayId: CGDirectDisplayID,
        traceActive: Bool,
        didApplyModifierResize: inout Bool
    ) -> DisplayAnimationPhaseTiming? {
        guard layoutState.modifierResizeDisplayId == displayId else { return nil }
        let previousAppliedLocation = controller?.mouseEventHandler.state.modifierMouseResize?.appliedLocation
        let hadPendingLocation = controller?.mouseEventHandler.state.modifierMouseResize?.pendingLocation != nil
        controller?.mouseEventHandler.tickModifierMouseResize(on: displayId)
        let updatedAppliedLocation = controller?.mouseEventHandler.state.modifierMouseResize?.appliedLocation
        didApplyModifierResize = hadPendingLocation
            && (updatedAppliedLocation != previousAppliedLocation || updatedAppliedLocation == nil)
        pauseModifierResizeDisplayLinkIfIdle(on: displayId)
        guard !hasDisplayAnimationWork(for: displayId) else { return nil }
        if didApplyModifierResize {
            var surfaceEndTime: CFTimeInterval = 0
            SkyLight.shared.withTransactionScope {
                controller?.surfaceReconciler.reconcileAnimationTick()
                surfaceEndTime = traceActive ? CACurrentMediaTime() : 0
            }
            return DisplayAnimationPhaseTiming(
                scrollEndTime: surfaceEndTime,
                dwindleEndTime: surfaceEndTime,
                surfaceEndTime: surfaceEndTime
            )
        }
        let endTime = traceActive ? CACurrentMediaTime() : 0
        return DisplayAnimationPhaseTiming(
            scrollEndTime: endTime, dwindleEndTime: endTime, surfaceEndTime: endTime
        )
    }

    @discardableResult
    func applyDisplayAnimationTick(
        target: CFTimeInterval,
        frameInterval: CFTimeInterval,
        displayId: CGDirectDisplayID,
        traceActive: Bool
    ) -> DisplayAnimationPhaseTiming {
        var didApplyModifierResize = false
        if let modifierOnlyTiming = tickModifierResizeIfNeeded(
            on: displayId,
            traceActive: traceActive,
            didApplyModifierResize: &didApplyModifierResize
        ) {
            return modifierOnlyTiming
        }

        var scrollEndTime: CFTimeInterval = 0
        var dwindleEndTime: CFTimeInterval = 0
        var surfaceEndTime: CFTimeInterval = 0
        SkyLight.shared.withTransactionScope {
            let time = Self.tickSampleTime(target: target, now: CACurrentMediaTime())
            let hadSwipe = workspaceSwipe.hasDisplayWork(displayId)
            let hadScroll = niriHandler.scrollAnimationByDisplay[displayId] != nil
            workspaceSwipe.tick(displayId: displayId, timestamp: time, frameInterval: frameInterval)
            let scroll = niriHandler.tickScrollAnimation(
                targetTime: time,
                displayId: displayId,
                frameInterval: frameInterval
            )
            scrollEndTime = traceActive ? CACurrentMediaTime() : 0
            let hadDwindle = dwindleHandler.dwindleAnimationByDisplay[displayId] != nil
            let reconcileSurfaces = (hadScroll && scroll == .reconcileSurfaces)
                || hadSwipe
                || didApplyModifierResize
                || layoutState.modifierResizeDisplayId == displayId
                || hadDwindle
            dwindleHandler.tickDwindleAnimation(targetTime: time, displayId: displayId)
            dwindleEndTime = traceActive ? CACurrentMediaTime() : 0
            if reconcileSurfaces { controller?.surfaceReconciler.reconcileAnimationTick() }
            surfaceEndTime = traceActive ? CACurrentMediaTime() : 0
        }
        return DisplayAnimationPhaseTiming(
            scrollEndTime: scrollEndTime,
            dwindleEndTime: dwindleEndTime,
            surfaceEndTime: surfaceEndTime
        )
    }

    private func activeDisplayId(
        for displayLink: CADisplayLink,
        hintedDisplayId: CGDirectDisplayID?
    ) -> CGDirectDisplayID? {
        let matchedDisplayId: CGDirectDisplayID? = if let hintedDisplayId,
                                                      layoutState.displayLinksByDisplay[hintedDisplayId] === displayLink
        {
            hintedDisplayId
        } else {
            layoutState.displayLinksByDisplay.first(where: { $0.value === displayLink })?.key
        }
        guard let displayId = matchedDisplayId else { return nil }
        performanceCounters?.displayLinkCallbacks &+= 1
        guard hasDisplayLinkWork(for: displayId) else {
            performanceCounters?.noWorkDisplayLinkCallbacks &+= 1
            stopDisplayLinkIfIdle(for: displayId, reason: .noWork)
            return nil
        }
        performanceCounters?.meaningfulDisplayLinkCallbacks &+= 1

        return displayId
    }
}
