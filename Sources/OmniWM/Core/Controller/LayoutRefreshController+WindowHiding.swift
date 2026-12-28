// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    struct HideTarget {
        let entry: WindowState
        let monitor: Monitor
        let side: HideSide
    }

    private enum HideOperationResolution {
        case movable(WindowPositionPlan, hiddenState: HiddenState)
        case alreadyHidden(WindowPositionPlan, hiddenState: HiddenState)
        case unavailable
    }

    struct PendingKeepAliveOverride {
        let entry: WindowState
        let monitor: Monitor
        let side: HideSide
        let reason: HideReason
        var frameOverride: CGRect?
    }

    private func resolveHideOperation(
        for entry: WindowState,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason,
        animationTick: Bool = false,
        trustsKnownFrames: Bool = false,
        preserveWorkspaceInactive: Bool = true,
        observedFrame: CGRect? = nil,
        observingParkBounds: ParkBoundsObservation? = nil,
        keepAlivePlan: KeepAliveParkingPlan? = nil,
        batchKeepAliveOverrides: [PendingKeepAliveOverride] = []
    ) -> HideOperationResolution {
        guard let controller else { return .unavailable }
        let preferredFrame = observedFrame
            ?? (animationTick ? controller.axManager.lastAppliedFrame(for: entry.windowId) : nil)
            ?? (trustsKnownFrames ? controller.axManager.knownFrame(for: entry.windowId) : nil)
        let liveFrame = preferredFrame == nil ? fastFrame(for: entry.token, axRef: entry.axRef) : nil
        var resolvedFrame = preferredFrame ?? liveFrame
            ?? controller.axManager.lastAppliedFrame(for: entry.windowId)
        if resolvedFrame == nil, !animationTick, let axRef = entry.axRef {
            resolvedFrame = try? AXWindowService.frame(axRef)
        }
        guard var frame = resolvedFrame else { return .unavailable }
        if animationTick, let liveOrigin = controller.axManager.skyLightLivePosition(for: entry.windowId) {
            frame.origin = liveOrigin
        }
        let hiddenState = updatedHiddenState(
            for: entry, frame: frame, monitor: monitor,
            policy: .init(side: side, reason: reason, preserveWorkspaceInactive: preserveWorkspaceInactive)
        )
        let resolvedKeepAlivePlan: KeepAliveParkingPlan? = if entry.ruleEffects.exemptFromParkingOcclusion {
            keepAliveParkingPlan(
                overrides: batchKeepAliveOverrides.filter { $0.entry.token != entry.token } + [
                    PendingKeepAliveOverride(
                        entry: entry,
                        monitor: monitor,
                        side: side,
                        reason: reason,
                        frameOverride: frame
                    )
                ]
            )
        } else {
            keepAlivePlan
        }
        guard let origin = liveFrameHideOrigin(
            for: frame,
            token: entry.token,
            isKeepAliveExempt: entry.ruleEffects.exemptFromParkingOcclusion,
            monitor: monitor,
            side: side,
            reason: reason,
            controller: controller,
            keepAlivePlan: resolvedKeepAlivePlan
        ) else {
            return .unavailable
        }

        let moveEpsilon: CGFloat = 0.01
        if abs(frame.origin.x - origin.x) < moveEpsilon, abs(frame.origin.y - origin.y) < moveEpsilon {
            var planOrigin = origin
            if let observingParkBounds, let liveFrame {
                planOrigin = Self.recordSettledParkBounds(
                    origin: origin, liveFrame: liveFrame, entry: entry,
                    observing: observingParkBounds, controller: controller
                )
            }
            return .alreadyHidden(
                WindowPositionPlan(entry: entry, frame: CGRect(origin: planOrigin, size: frame.size)),
                hiddenState: hiddenState
            )
        }
        return .movable(
            WindowPositionPlan(entry: entry, frame: CGRect(origin: origin, size: frame.size)),
            hiddenState: hiddenState
        )
    }

    @inline(never)
    private static func recordSettledParkBounds(
        origin: CGPoint,
        liveFrame: CGRect,
        entry: borrowing WindowState,
        observing observation: ParkBoundsObservation,
        controller: borrowing WMController
    ) -> CGPoint {
        let moveEpsilon: CGFloat = 0.01
        let aligned: CGPoint = if let verified = controller.axManager.verifiedParkFrame(for: entry.windowId),
                                  verified.size == liveFrame.size,
                                  abs(verified.origin.x - origin.x) < moveEpsilon,
                                  abs(verified.origin.y - origin.y) < moveEpsilon
        { verified.origin } else { origin }
        if abs(liveFrame.origin.x - aligned.x) < moveEpsilon,
           abs(liveFrame.origin.y - aligned.y) < moveEpsilon,
           let windowId = UInt32(exactly: entry.windowId),
           controller.axEventHandler.hasSuccessfulWindowSubscription(windowId),
           !hasOutstandingFrameWrite(for: entry.token, axManager: controller.axManager)
        {
            controller.axManager.parkLedger.noteObservedParkBounds(
                CGRect(origin: aligned, size: liveFrame.size), entry: entry, observation: observation
            )
        }
        return aligned
    }

    private func updatedHiddenState(
        for entry: WindowState,
        frame: CGRect,
        monitor: Monitor,
        policy: HiddenStatePolicy
    ) -> HiddenState {
        guard let controller else {
            return HiddenState(
                proportionalPosition: .zero,
                referenceMonitorId: nil,
                reason: hiddenWindowReason(
                    for: policy,
                    existingState: nil
                )
            )
        }

        let existingState = controller.workspaceManager.hiddenState(for: entry.token)
        let proportionalPosition: CGPoint
        let referenceMonitorId: Monitor.ID?

        if let source = hiddenPlacementFrame(
            for: entry, frame: frame, monitor: monitor, reason: policy.reason, existingState: existingState
        ) {
            let referenceMonitor = source.center.monitorApproximation(in: controller.workspaceManager.monitors)
                ?? monitor
            proportionalPosition = self.proportionalPosition(topLeft: source.topLeftCorner, in: referenceMonitor.frame)
            referenceMonitorId = referenceMonitor.id
        } else {
            proportionalPosition = existingState?.proportionalPosition ?? .zero
            referenceMonitorId = existingState?.referenceMonitorId
        }

        return HiddenState(
            proportionalPosition: proportionalPosition,
            referenceMonitorId: referenceMonitorId,
            reason: hiddenWindowReason(
                for: policy,
                existingState: existingState
            )
        )
    }

    private func hiddenWindowReason(
        for policy: HiddenStatePolicy,
        existingState: HiddenState?
    ) -> HiddenReason {
        if existingState?.isScratchpad == true, policy.reason != .scratchpad {
            return .scratchpad
        }

        if policy.preserveWorkspaceInactive,
           existingState?.workspaceInactive == true,
           policy.reason == .layoutTransient
        {
            return .workspaceInactive
        }

        switch policy.reason {
        case .workspaceInactive:
            return .workspaceInactive
        case .layoutTransient:
            return .layoutTransient(policy.side)
        case .scratchpad:
            return .scratchpad
        }
    }

    @discardableResult
    func hideWindow(
        _ entry: WindowState,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason,
        observedFrame: CGRect? = nil,
        reconcileKeepAliveSiblings: Bool = true
    ) -> Bool {
        guard let controller else { return false }
        if entry.target.hostedMetadata != nil {
            return hideHostedWindow(
                entry,
                monitor: monitor,
                side: side,
                reason: reason,
                preserveWorkspaceInactive: true
            )
        }
        let frameEntry = (pid: entry.pid, windowId: entry.windowId)
        switch resolveHideOperation(
            for: entry,
            monitor: monitor,
            side: side,
            reason: reason,
            observedFrame: observedFrame
        ) {
        case let .movable(plan, hiddenState):
            let deferKeepAlive = entry.ruleEffects.exemptFromParkingOcclusion
                || controller.workspaceManager.hasParkingOcclusionExemptWindows
                || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
            if deferKeepAlive {
                controller.keepAliveReconciliationDeferralDepth += 1
            }
            controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
            controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide")
            controller.axManager.suppressFrameWrites([frameEntry])
            applyParkPositionPlans([plan], movablePlans: [plan], animationTick: false)
            if deferKeepAlive {
                controller.keepAliveReconciliationDeferralDepth = max(
                    0,
                    controller.keepAliveReconciliationDeferralDepth - 1
                )
            }
            if reconcileKeepAliveSiblings,
               entry.ruleEffects.exemptFromParkingOcclusion
               || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
            {
                reconcileKeepAliveState(excluding: [entry.token])
            }
            return true
        case let .alreadyHidden(plan, hiddenState):
            let deferKeepAlive = entry.ruleEffects.exemptFromParkingOcclusion
                || controller.workspaceManager.hasParkingOcclusionExemptWindows
                || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
            if deferKeepAlive {
                controller.keepAliveReconciliationDeferralDepth += 1
            }
            controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
            controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide")
            controller.axManager.suppressFrameWrites([frameEntry])
            applyParkPositionPlans([plan], movablePlans: [], animationTick: false)
            if deferKeepAlive {
                controller.keepAliveReconciliationDeferralDepth = max(
                    0,
                    controller.keepAliveReconciliationDeferralDepth - 1
                )
            }
            if reconcileKeepAliveSiblings,
               entry.ruleEffects.exemptFromParkingOcclusion
               || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
            {
                reconcileKeepAliveState(excluding: [entry.token])
            }
            return true
        case .unavailable:
            controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide-unavailable")
            controller.axManager.suppressFrameWrites([frameEntry])
            return false
        }
    }

    func applyLayoutTransientHides(
        _ hiddenEntries: [(entry: WindowState, side: HideSide)],
        monitor: Monitor,
        isAnimationTick: Bool,
        preserveWorkspaceInactive: Bool,
        afterFrameWritesOf awaitedWindowIds: Set<Int> = [],
        requiresNativePark: Bool = false,
        trustsKnownFrames: Bool = false,
        beforeParking: () -> Void = {}
    ) {
        guard !hiddenEntries.isEmpty else { return beforeParking() }
        applyHides(
            hiddenEntries.map { HideTarget(entry: $0.entry, monitor: monitor, side: $0.side) },
            reason: .layoutTransient,
            isAnimationTick: isAnimationTick,
            preserveWorkspaceInactive: preserveWorkspaceInactive,
            afterFrameWritesOf: awaitedWindowIds,
            requiresNativePark: requiresNativePark,
            trustsKnownFrames: trustsKnownFrames,
            beforeParking: beforeParking
        )
    }

    func applyHides(
        _ targets: [HideTarget],
        reason: HideReason,
        isAnimationTick: Bool = false,
        preserveWorkspaceInactive: Bool = true,
        afterFrameWritesOf awaitedWindowIds: Set<Int> = [],
        requiresNativePark: Bool = false,
        trustsKnownFrames: Bool = false,
        beforeParking: () -> Void = {}
    ) {
        guard !targets.isEmpty, let controller else { return beforeParking() }
        let observationEpoch = isAnimationTick ? nil : primeHideFrames(
            for: targets, mayObserve: reason == .workspaceInactive, trustsKnownFrames: trustsKnownFrames,
            controller: controller
        )
        var hiddenJobs: [(pid: pid_t, windowId: Int)] = []
        hiddenJobs.reserveCapacity(targets.count)
        var parkPlans: [WindowPositionPlan] = []
        parkPlans.reserveCapacity(targets.count)
        var movableParkPlans: [WindowPositionPlan] = []
        movableParkPlans.reserveCapacity(targets.count)

        let hasAnyKeepAlive = controller.workspaceManager.hasParkingOcclusionExemptWindows
            || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
        let batchHasExemptTarget = hasAnyKeepAlive && targets.contains {
            $0.entry.ruleEffects.exemptFromParkingOcclusion && $0.entry.target.hostedMetadata == nil
        }
        let batchKeepAliveOverrides: [PendingKeepAliveOverride] = batchHasExemptTarget
            ? targets.compactMap { target in
                guard target.entry.ruleEffects.exemptFromParkingOcclusion,
                      target.entry.target.hostedMetadata == nil
                else {
                    return nil
                }
                return PendingKeepAliveOverride(
                    entry: target.entry,
                    monitor: target.monitor,
                    side: target.side,
                    reason: reason,
                    frameOverride: nil
                )
            }
            : []
        let keepAlivePlan: KeepAliveParkingPlan = hasAnyKeepAlive
            ? keepAliveParkingPlan(overrides: batchKeepAliveOverrides)
            : .empty

        if hasAnyKeepAlive {
            controller.keepAliveReconciliationDeferralDepth += 1
        }
        withTerminalHideBounds(for: targets, eligible: !isAnimationTick && !trustsKnownFrames) { bounds in
            for target in targets {
                let entry = target.entry
                if routeHostedHide(target, reason: reason, preserveInactive: preserveWorkspaceInactive) { continue }
                let observation = parkBoundsObservation(
                    for: target,
                    epoch: observationEpoch,
                    controller: controller
                )
                let observedFrame = parkFrame(
                    entry.token,
                    matching: observation,
                    in: bounds,
                    controller: controller
                )
                if reason == .workspaceInactive, observation != nil, let observedFrame,
                   isSettledWorkspaceInactivePark(
                       entry: entry,
                       monitor: target.monitor,
                       side: target.side,
                       reusableFrame: observedFrame,
                       keepAlivePlan: hasAnyKeepAlive ? keepAlivePlan : nil,
                       controller: controller
                   )
                { continue }
                hiddenJobs.append((entry.pid, entry.windowId))
                switch resolveHideOperation(
                    for: entry,
                    monitor: target.monitor, side: target.side,
                    reason: reason,
                    animationTick: isAnimationTick,
                    trustsKnownFrames: trustsKnownFrames,
                    preserveWorkspaceInactive: preserveWorkspaceInactive,
                    observedFrame: observedFrame,
                    observingParkBounds: observation,
                    keepAlivePlan: hasAnyKeepAlive ? keepAlivePlan : nil,
                    batchKeepAliveOverrides: batchKeepAliveOverrides
                ) {
                case let .movable(movePlan, hiddenState):
                    controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
                    parkPlans.append(movePlan)
                    movableParkPlans.append(movePlan)
                case let .alreadyHidden(plan, hiddenState):
                    controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
                    parkPlans.append(plan)
                case .unavailable:
                    break
                }
            }
        }

        if !hiddenJobs.isEmpty {
            controller.axManager.cancelPendingFrameJobs(hiddenJobs, reason: "hide-batch")
            controller.axManager.suppressFrameWrites(hiddenJobs)
        }
        beforeParking()
        if !parkPlans.isEmpty {
            applyParkPositionPlans(
                parkPlans, movablePlans: movableParkPlans,
                animationTick: isAnimationTick && !requiresNativePark, afterFrameWritesOf: awaitedWindowIds,
                waitsForPositionWrites: reason == .layoutTransient
            )
        }
        if hasAnyKeepAlive {
            controller.keepAliveReconciliationDeferralDepth = max(
                0,
                controller.keepAliveReconciliationDeferralDepth - 1
            )
            if batchHasExemptTarget || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty {
                reconcileKeepAliveState()
            }
        }
    }

    private func isSettledWorkspaceInactivePark(
        entry: WindowState,
        monitor: Monitor,
        side: HideSide,
        reusableFrame: CGRect,
        keepAlivePlan: KeepAliveParkingPlan?,
        controller: borrowing WMController
    ) -> Bool {
        let moveEpsilon: CGFloat = 0.01
        guard entry.hiddenState?.reason == .workspaceInactive,
              let verifiedFrame = controller.axManager.verifiedParkFrame(for: entry.windowId),
              abs(verifiedFrame.origin.x - reusableFrame.origin.x) < moveEpsilon,
              abs(verifiedFrame.origin.y - reusableFrame.origin.y) < moveEpsilon,
              verifiedFrame.size == reusableFrame.size
        else { return false }
        guard entry.ruleEffects.exemptFromParkingOcclusion || (keepAlivePlan?.reservationsByEdge.isEmpty == false)
        else {
            return true
        }
        guard let expectedOrigin = liveFrameHideOrigin(
            for: reusableFrame,
            token: entry.token,
            isKeepAliveExempt: entry.ruleEffects.exemptFromParkingOcclusion,
            monitor: monitor,
            side: side,
            reason: .workspaceInactive,
            controller: controller,
            keepAlivePlan: keepAlivePlan
        ) else { return false }
        return abs(reusableFrame.origin.x - expectedOrigin.x) < moveEpsilon
            && abs(reusableFrame.origin.y - expectedOrigin.y) < moveEpsilon
    }

    private func primeHideFrames(
        for targets: borrowing [HideTarget],
        mayObserve: Bool,
        trustsKnownFrames: Bool,
        controller: borrowing WMController
    ) -> ParkBoundsObservationEpoch? {
        let epoch = parkObservationEpoch(
            controller: controller, eligible: mayObserve && !trustsKnownFrames
        )
        primeFrames(for: targets) { target in
            if trustsKnownFrames { return controller.axManager.hasKnownFrame(for: target.entry.windowId) }
            guard let observation = parkBoundsObservation(for: target, epoch: epoch, controller: controller) else {
                return false
            }
            return parkFrame(target.entry.token, matching: observation, controller: controller) != nil
        }
        return epoch
    }

    @inline(__always)
    private func parkFrame(
        _ token: WindowToken,
        matching observation: ParkBoundsObservation?,
        in bounds: [UInt32: CGRect]? = nil,
        controller: borrowing WMController
    ) -> CGRect? {
        if let bounds, let id = UInt32(exactly: token.windowId), let frame = bounds[id] {
            return ScreenCoordinateSpace.toAppKit(rect: frame)
        }
        guard let observation else { return nil }
        let axManager = controller.axManager
        guard let frame = axManager.parkLedger.observedParkBounds(
                  for: token.windowId,
                  matching: observation
              ),
              !Self.hasOutstandingFrameWrite(for: token, axManager: axManager)
        else { return nil }
        return frame
    }

    @inline(__always)
    private static func hasOutstandingFrameWrite(for token: WindowToken, axManager: borrowing AXManager) -> Bool {
        axManager.hasLedgerFrameWrite(for: token.windowId) || hasOutstandingMailboxFrameWrite(for: token)
    }

    @inline(never)
    private static func hasOutstandingMailboxFrameWrite(for token: WindowToken) -> Bool {
        AppAXContextRegistry.hasOutstandingFrameWrite(for: token)
    }

    private func parkObservationEpoch(
        controller: borrowing WMController,
        eligible: Bool
    ) -> ParkBoundsObservationEpoch? {
        guard eligible,
              parkFrameRegistrationsAvailableForTesting ?? CGSEventObserver.shared.hasParkObservationRegistrations,
              !SkyLight.shared.isTransactionScopeActive,
              !controller.eventIntake.isDeliveringEvents,
              !controller.eventIntake.hasPendingEvents
        else { return nil }
        let handler = controller.axEventHandler
        guard let revision = handler.currentWindowSubscriptionRevision else { return nil }
        return ParkBoundsObservationEpoch(
            subscriptionRevision: revision,
            geometryRevision: handler.frameObservations.parkedWindowGeometryRevision
        )
    }

    private func parkBoundsObservation(
        for target: borrowing HideTarget,
        epoch: ParkBoundsObservationEpoch?,
        controller: borrowing WMController
    ) -> ParkBoundsObservation? {
        guard let epoch,
              target.entry.hiddenState?.workspaceInactive == true,
              target.entry.layoutReason == .standard,
              case .external = target.entry.target,
              !hasPendingRevealTransaction(for: target.entry.windowId),
              !controller.workspaceManager.isWindowSuppressedByMacOS(target.entry)
        else { return nil }
        return ParkBoundsObservation(
            admission: target.entry.admission,
            monitorId: target.monitor.id,
            side: target.side,
            epoch: epoch,
            appVisibilityGeneration: controller.workspaceManager.appVisibilityGeneration(for: target.entry.pid)
        )
    }

    private func routeHostedHide(
        _ target: HideTarget, reason: HideReason, preserveInactive: Bool
    ) -> Bool {
        guard target.entry.target.hostedMetadata != nil else { return false }
        _ = hideHostedWindow(
            target.entry,
            monitor: target.monitor,
            side: target.side,
            reason: reason,
            preserveWorkspaceInactive: preserveInactive
        )
        return true
    }

    private func hideHostedWindow(
        _ entry: WindowState, monitor: Monitor, side: HideSide, reason: HideReason,
        preserveWorkspaceInactive: Bool
    ) -> Bool {
        guard let controller, let frame = controller.shellAppWindowManager.frame(for: entry.token) else { return false }
        let state = updatedHiddenState(
            for: entry, frame: frame, monitor: monitor,
            policy: .init(side: side, reason: reason, preserveWorkspaceInactive: preserveWorkspaceInactive)
        )
        controller.workspaceManager.setHiddenState(state, for: entry.token)
        return controller.shellAppWindowManager.setHidden(true, for: entry.token)
    }

    func currentKeepAliveParkingPlan() -> KeepAliveParkingPlan {
        keepAliveParkingPlan(overrides: [])
    }

    func isCurrentlyRevealing(windowId: Int) -> Bool {
        hasPendingRevealTransaction(for: windowId)
            || dwindleHandler.groupReveals.pendingGroupRevealTransactionId(for: windowId) != nil
    }

    func keepAliveParkingPlan(overrides: [PendingKeepAliveOverride]) -> KeepAliveParkingPlan {
        guard let controller else { return .empty }
        if overrides.isEmpty, !controller.workspaceManager.hasParkingOcclusionExemptWindows {
            return .empty
        }
        var hasExemptCandidate = overrides.contains {
            $0.entry.ruleEffects.exemptFromParkingOcclusion && $0.entry.axRef != nil
        }
        if !hasExemptCandidate {
            guard controller.workspaceManager.hasParkingOcclusionExemptWindows else {
                return .empty
            }
            controller.workspaceManager.windowQueries.forEachEntry(&hasExemptCandidate) { found, entry in
                if !found,
                   entry.ruleEffects.exemptFromParkingOcclusion,
                   entry.axRef != nil
                {
                    found = true
                }
            }
        }
        guard hasExemptCandidate else { return .empty }

        var overridesByToken: [WindowToken: PendingKeepAliveOverride] = [:]
        overridesByToken.reserveCapacity(overrides.count)
        for override in overrides {
            overridesByToken[override.entry.token] = override
        }

        let preferredSides = preferredHideSides(for: controller.workspaceManager.monitors)
        var candidates: [KeepAliveParkingCandidate] = []

        func appendCandidate(
            entry: WindowState,
            monitor: Monitor,
            side: HideSide,
            reason: HideReason,
            frameOverride: CGRect?
        ) {
            guard entry.ruleEffects.exemptFromParkingOcclusion,
                  entry.axRef != nil,
                  entry.layoutReason == .standard,
                  !controller.workspaceManager.isWindowSuppressedByMacOS(entry),
                  !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
                  !controller.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId),
                  !controller.isManagedWindowSuspendedForNativeFullscreen(entry.token)
            else {
                return
            }
            let parkedFrame = entry.hiddenState != nil
                ? controller.axManager.parkTargetFrame(for: entry.windowId)
                : nil
            let resolvedFrame = frameOverride
                ?? parkedFrame
                ?? controller.axManager.knownFrame(for: entry.windowId)
                ?? fastFrame(for: entry.token, axRef: entry.axRef)
                ?? controller.axManager.lastAppliedFrame(for: entry.windowId)
                ?? entry.observedState.frame
                ?? entry.axRef.flatMap { try? AXWindowService.frame($0) }
            guard let frame = resolvedFrame, frame.size.hasFinitePositiveDimensions() else {
                return
            }
            let (requestedEdge, orthogonalOrigin) = hideAxisParameters(
                for: frame,
                monitor: monitor,
                side: side,
                reason: reason,
                controller: controller
            )
            candidates.append(
                KeepAliveParkingCandidate(
                    token: entry.token,
                    admission: entry.admission,
                    monitor: HiddenPlacementMonitorContext(monitor),
                    requestedEdge: requestedEdge,
                    preferredOrthogonalOrigin: orthogonalOrigin,
                    size: frame.size
                )
            )
        }

        var existingEntries: [WindowState] = []
        controller.workspaceManager.windowQueries.forEachEntry(&existingEntries) { matches, entry in
            guard entry.ruleEffects.exemptFromParkingOcclusion, entry.axRef != nil else { return }
            matches.append(entry)
        }
        for entry in existingEntries {
            if let override = overridesByToken.removeValue(forKey: entry.token) {
                appendCandidate(
                    entry: override.entry,
                    monitor: override.monitor,
                    side: override.side,
                    reason: override.reason,
                    frameOverride: override.frameOverride
                )
                continue
            }
            guard let resolved = keepAliveCandidateTarget(
                for: entry,
                preferredSides: preferredSides,
                controller: controller
            ) else {
                continue
            }
            appendCandidate(
                entry: entry,
                monitor: resolved.monitor,
                side: resolved.side,
                reason: resolved.reason,
                frameOverride: nil
            )
        }
        for override in overrides where overridesByToken[override.entry.token] != nil {
            appendCandidate(
                entry: override.entry,
                monitor: override.monitor,
                side: override.side,
                reason: override.reason,
                frameOverride: override.frameOverride
            )
        }

        return KeepAliveParkingPlan.resolve(
            candidates: candidates,
            monitors: controller.workspaceManager.hiddenPlacementMonitors,
            obstacles: parkingObstacles,
            baseReveal: Self.hiddenWindowEdgeRevealEpsilon
        )
    }

    private func keepAliveCandidateTarget(
        for entry: borrowing WindowState,
        preferredSides: [Monitor.ID: HideSide],
        controller: borrowing WMController
    ) -> (monitor: Monitor, side: HideSide, reason: HideReason)? {
        if let hiddenState = entry.hiddenState {
            return parkedMonitorAndSide(
                for: entry,
                hiddenState: hiddenState,
                preferredSides: preferredSides,
                controller: controller
            )
        }
        guard !isCurrentlyRevealing(windowId: entry.windowId),
              let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id != entry.workspaceId
        else {
            return nil
        }
        return (monitor, preferredSides[monitor.id] ?? .right, .workspaceInactive)
    }

    func parkedMonitorAndSide(
        for entry: borrowing WindowState,
        hiddenState: borrowing HiddenState,
        preferredSides: [Monitor.ID: HideSide],
        controller: borrowing WMController
    ) -> (monitor: Monitor, side: HideSide, reason: HideReason)? {
        let workspaceId = entry.workspaceId
        switch hiddenState.reason {
        case .workspaceInactive:
            guard let monitor = controller.workspaceManager.monitor(for: workspaceId),
                  controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id != workspaceId
            else { return nil }
            return (monitor, preferredSides[monitor.id] ?? .right, .workspaceInactive)
        case let .layoutTransient(side):
            guard !isCurrentlyRevealing(windowId: entry.windowId),
                  let monitor = controller.workspaceManager.monitor(for: workspaceId)
            else { return nil }
            return (monitor, side, .layoutTransient)
        case .scratchpad:
            guard !isCurrentlyRevealing(windowId: entry.windowId) else { return nil }
            let monitor: Monitor?
            if let referenceMonitorId = hiddenState.referenceMonitorId,
               let referenceMonitor = controller.workspaceManager.monitor(byId: referenceMonitorId)
            {
                monitor = referenceMonitor
            } else if let workspaceMonitor = controller.workspaceManager.monitor(for: workspaceId) {
                monitor = workspaceMonitor
            } else {
                monitor = controller.workspaceManager.monitors.first
            }
            guard let monitor else { return nil }
            return (monitor, preferredSides[monitor.id] ?? .right, .scratchpad)
        }
    }

    private func hideAxisParameters(
        for frame: CGRect,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason,
        controller: borrowing WMController
    ) -> (requestedEdge: AxisHideEdge, orthogonalOrigin: CGFloat) {
        switch reason {
        case .workspaceInactive,
             .scratchpad:
            return (AxisHideEdge(encodedHideSide: side), frame.origin.y)
        case .layoutTransient:
            switch controller.settings.monitors.effectiveOrientation(for: monitor) {
            case .horizontal:
                return (AxisHideEdge(encodedHideSide: side), frame.origin.y)
            case .vertical:
                let orthogonalOrigin = min(
                    monitor.visibleFrame.midY - frame.height / 2,
                    monitor.visibleFrame.maxY - frame.height
                ).roundedToPhysicalPixel(scale: monitor.backingScale)
                return (.minimum, orthogonalOrigin)
            }
        }
    }

    func liveFrameHideOrigin(
        for frame: CGRect,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason
    ) -> CGPoint? {
        guard let controller else { return nil }
        return liveFrameHideOrigin(
            for: frame,
            monitor: monitor,
            side: side,
            reason: reason,
            controller: controller
        )
    }

    func liveFrameHideOrigin(
        for frame: CGRect,
        token: WindowToken? = nil,
        isKeepAliveExempt: Bool = false,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason,
        controller: borrowing WMController,
        keepAlivePlan: KeepAliveParkingPlan? = nil
    ) -> CGPoint? {
        let reservations: [ParkingEdgeReservationKey: ParkingEdgeKeepAliveReservation]?
        if isKeepAliveExempt || keepAlivePlan != nil || controller.workspaceManager.hasParkingOcclusionExemptWindows {
            if isKeepAliveExempt, let token {
                let plan: KeepAliveParkingPlan
                if let keepAlivePlan {
                    plan = keepAlivePlan
                } else if let entry = controller.workspaceManager.entry(for: token) {
                    plan = keepAliveParkingPlan(
                        overrides: [
                            PendingKeepAliveOverride(
                                entry: entry,
                                monitor: monitor,
                                side: side,
                                reason: reason,
                                frameOverride: frame
                            )
                        ]
                    )
                } else {
                    plan = currentKeepAliveParkingPlan()
                }
                if let placement = plan.placementsByToken[token] {
                    return placement.origin
                }
                reservations = plan.reservationsByEdge.isEmpty ? nil : plan.reservationsByEdge
            } else {
                let activePlan = keepAlivePlan ?? currentKeepAliveParkingPlan()
                reservations = activePlan.reservationsByEdge.isEmpty ? nil : activePlan.reservationsByEdge
            }
        } else {
            reservations = nil
        }
        let (requestedEdge, orthogonalOrigin) = hideAxisParameters(
            for: frame,
            monitor: monitor,
            side: side,
            reason: reason,
            controller: controller
        )
        return HiddenWindowPlacementResolver(
            monitor: HiddenPlacementMonitorContext(monitor),
            monitors: controller.workspaceManager.hiddenPlacementMonitors,
            obstacles: parkingObstacles,
            keepAliveReservations: reservations
        ).placement(
            for: frame.size,
            requestedEdge: requestedEdge,
            orthogonalOrigin: orthogonalOrigin,
            baseReveal: Self.hiddenWindowEdgeRevealEpsilon,
            orientation: .horizontal
        ).origin
    }
}

extension LayoutRefreshController {
    private struct HiddenStatePolicy {
        let side: HideSide
        let reason: HideReason
        let preserveWorkspaceInactive: Bool
    }
}
