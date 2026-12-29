// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension LayoutRefreshController {
    struct HiddenStatePolicy {
        let side: HideSide
        let reason: HideReason
        let preserveWorkspaceInactive: Bool
    }

    struct HideBatchKeepAliveContext {
        let hasAnyKeepAlive: Bool
        let batchHasExemptTarget: Bool
        let overrides: [PendingKeepAliveOverride]
        let plan: KeepAliveParkingPlan
    }

    @inline(__always)
    func hideOperationKeepAlivePlan(
        for entry: WindowState,
        frame: CGRect,
        target: ParkedMonitorTarget,
        keepAlivePlan: KeepAliveParkingPlan?,
        batchKeepAliveOverrides: [PendingKeepAliveOverride]
    ) -> KeepAliveParkingPlan? {
        guard entry.ruleEffects.exemptFromParkingOcclusion else {
            return keepAlivePlan
        }
        var overrides = batchKeepAliveOverrides.filter { $0.entry.token != entry.token }
        overrides.append(
            PendingKeepAliveOverride(
                entry: entry,
                monitor: target.monitor,
                side: target.side,
                reason: target.reason,
                frameOverride: frame
            )
        )
        return keepAliveParkingPlan(overrides: overrides)
    }

    @inline(__always)
    func finalizeHideBatchKeepAlive(
        _ keepAliveContext: borrowing HideBatchKeepAliveContext,
        controller: borrowing WMController
    ) {
        guard keepAliveContext.hasAnyKeepAlive else { return }
        controller.keepAliveReconciliationDeferralDepth = max(
            0,
            controller.keepAliveReconciliationDeferralDepth - 1
        )
        if keepAliveContext.batchHasExemptTarget
            || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
        {
            reconcileKeepAliveState()
        }
    }

    @inline(__always)
    func makeHideBatchKeepAliveContext(
        for targets: borrowing [HideTarget],
        reason: HideReason,
        controller: borrowing WMController
    ) -> HideBatchKeepAliveContext {
        let hasAnyKeepAlive = controller.workspaceManager.hasParkingOcclusionExemptWindows
            || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
        let batchHasExemptTarget = hasAnyKeepAlive && targets.contains {
            $0.entry.ruleEffects.exemptFromParkingOcclusion && $0.entry.target.hostedMetadata == nil
        }
        let overrides: [PendingKeepAliveOverride] = batchHasExemptTarget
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
        let plan: KeepAliveParkingPlan = hasAnyKeepAlive
            ? keepAliveParkingPlan(overrides: overrides)
            : .empty
        return HideBatchKeepAliveContext(
            hasAnyKeepAlive: hasAnyKeepAlive,
            batchHasExemptTarget: batchHasExemptTarget,
            overrides: overrides,
            plan: plan
        )
    }

    func updatedHiddenState(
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

    func routeHostedHide(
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

    func hideHostedWindow(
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

    @inline(never)
    static func recordSettledParkBounds(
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

    func isSettledWorkspaceInactivePark(
        target: borrowing HideTarget,
        reusableFrame: CGRect,
        keepAlivePlan: KeepAliveParkingPlan?,
        controller: borrowing WMController
    ) -> Bool {
        let entry = target.entry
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
            monitor: target.monitor,
            side: target.side,
            reason: .workspaceInactive,
            controller: controller,
            keepAlivePlan: keepAlivePlan
        ) else { return false }
        return abs(reusableFrame.origin.x - expectedOrigin.x) < moveEpsilon
            && abs(reusableFrame.origin.y - expectedOrigin.y) < moveEpsilon
    }

    func primeHideFrames(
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
    func parkFrame(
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
    static func hasOutstandingFrameWrite(for token: WindowToken, axManager: borrowing AXManager) -> Bool {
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

    func parkBoundsObservation(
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
}
