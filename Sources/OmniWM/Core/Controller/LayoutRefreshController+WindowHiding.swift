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

    private struct HideSourceFrameQuery {
        let animationTick: Bool
        let trustsKnownFrames: Bool
        let observedFrame: CGRect?
        let observingParkBounds: ParkBoundsObservation?
    }

    private struct ResolvedHideSourceFrame {
        let frame: CGRect
        let liveFrame: CGRect?
        let observingParkBounds: ParkBoundsObservation?
    }

    struct PendingKeepAliveOverride {
        let entry: WindowState
        let monitor: Monitor
        let side: HideSide
        let reason: HideReason
        var frameOverride: CGRect?
    }

    private struct HideBatchOptions {
        let reason: HideReason
        let isAnimationTick: Bool
        let preserveWorkspaceInactive: Bool
        let trustsKnownFrames: Bool
    }

    private struct HideBatchExecutionContext {
        let options: HideBatchOptions
        let observationEpoch: ParkBoundsObservationEpoch?
        let bounds: [UInt32: CGRect]?
        let keepAlive: HideBatchKeepAliveContext?
    }

    private struct HideBatchPlans {
        var hiddenJobs: [(pid: pid_t, windowId: Int)] = []
        var parkPlans: [WindowPositionPlan] = []
        var movableParkPlans: [WindowPositionPlan] = []
    }

    @inline(__always)
    private func resolveHideSourceFrame(
        for entry: borrowing WindowState,
        query: HideSourceFrameQuery,
        controller: borrowing WMController
    ) -> ResolvedHideSourceFrame? {
        let windowId = entry.windowId
        let token = entry.token
        let axRef = entry.axRef
        let axManager = controller.axManager
        var preferredFrame = query.observedFrame
        if preferredFrame == nil, query.animationTick {
            preferredFrame = axManager.lastAppliedFrame(for: windowId)
        }
        if preferredFrame == nil, query.trustsKnownFrames {
            preferredFrame = axManager.knownFrame(for: windowId)
        }
        let liveFrame = preferredFrame == nil ? fastFrame(for: token, axRef: axRef) : nil
        var resolvedFrame = preferredFrame ?? liveFrame
        if resolvedFrame == nil {
            resolvedFrame = axManager.lastAppliedFrame(for: windowId)
        }
        if resolvedFrame == nil, !query.animationTick, let axRef {
            resolvedFrame = try? AXWindowService.frame(axRef)
        }
        guard var frame = resolvedFrame else { return nil }
        if query.animationTick, let liveOrigin = axManager.skyLightLivePosition(for: windowId) {
            frame.origin = liveOrigin
        }
        return ResolvedHideSourceFrame(
            frame: frame,
            liveFrame: liveFrame,
            observingParkBounds: query.observingParkBounds
        )
    }

    @inline(__always)
    private func resolveHideOperation(
        for entry: borrowing WindowState,
        monitor: borrowing Monitor,
        side: HideSide,
        reason: HideReason,
        animationTick: Bool = false,
        trustsKnownFrames: Bool = false,
        preserveWorkspaceInactive: Bool = true,
        observedFrame: CGRect? = nil,
        observingParkBounds: ParkBoundsObservation? = nil,
        keepAlivePlan: KeepAliveParkingPlan? = nil,
        batchKeepAliveOverrides: [PendingKeepAliveOverride]? = nil,
        controller: borrowing WMController
    ) -> HideOperationResolution {
        let query = HideSourceFrameQuery(
            animationTick: animationTick,
            trustsKnownFrames: trustsKnownFrames,
            observedFrame: observedFrame,
            observingParkBounds: observingParkBounds
        )
        guard let resolved = resolveHideSourceFrame(
                  for: entry,
                  query: query,
                  controller: controller
              ),
              resolved.frame.origin.x.isFinite,
              resolved.frame.origin.y.isFinite,
              resolved.frame.size.hasFinitePositiveDimensions()
        else { return .unavailable }
        let frame = resolved.frame
        let hiddenState = updatedHiddenState(
            for: entry, frame: frame, monitor: monitor,
            policy: .init(side: side, reason: reason, preserveWorkspaceInactive: preserveWorkspaceInactive),
            controller: controller
        )
        let resolvedKeepAlivePlan: KeepAliveParkingPlan? = if let keepAlivePlan { keepAlivePlan }
        else if entry.ruleEffects.exemptFromParkingOcclusion {
            hideOperationKeepAlivePlan(
                for: copy entry, frame: frame,
                target: ParkedMonitorTarget(monitor: copy monitor, side: side, reason: reason),
                keepAlivePlan: nil, batchKeepAliveOverrides: batchKeepAliveOverrides
            )
        } else { nil }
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
        return makeHideOperationResolution(
            entry: entry,
            source: resolved,
            origin: origin,
            hiddenState: hiddenState,
            controller: controller
        )
    }

    @inline(__always)
    private func makeHideOperationResolution(
        entry: borrowing WindowState,
        source: ResolvedHideSourceFrame,
        origin: CGPoint,
        hiddenState: HiddenState,
        controller: borrowing WMController
    ) -> HideOperationResolution {
        let frame = source.frame
        let moveEpsilon: CGFloat = 0.01
        if abs(frame.origin.x - origin.x) < moveEpsilon, abs(frame.origin.y - origin.y) < moveEpsilon {
            var planOrigin = origin
            if let observingParkBounds = source.observingParkBounds, let liveFrame = source.liveFrame {
                planOrigin = Self.recordSettledParkBounds(
                    origin: origin, liveFrame: liveFrame, entry: entry,
                    observing: observingParkBounds, controller: controller
                )
            }
            return .alreadyHidden(
                WindowPositionPlan(entry: copy entry, frame: CGRect(origin: planOrigin, size: frame.size)),
                hiddenState: hiddenState
            )
        }
        return .movable(
            WindowPositionPlan(entry: copy entry, frame: CGRect(origin: origin, size: frame.size)),
            hiddenState: hiddenState
        )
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
        let resolution = resolveHideOperation(
            for: entry,
            monitor: monitor,
            side: side,
            reason: reason,
            observedFrame: observedFrame,
            controller: controller
        )
        switch resolution {
        case .movable,
             .alreadyHidden:
            commitSingleWindowHide(
                entry: entry,
                resolution: resolution,
                reconcileKeepAliveSiblings: reconcileKeepAliveSiblings,
                controller: controller
            )
            return true
        case .unavailable:
            controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide-unavailable")
            controller.axManager.suppressFrameWrites([frameEntry])
            return false
        }
    }

    @inline(__always)
    private func commitSingleWindowHide(
        entry: borrowing WindowState,
        resolution: HideOperationResolution,
        reconcileKeepAliveSiblings: Bool,
        controller: borrowing WMController
    ) {
        let plan: WindowPositionPlan
        let isMovable: Bool
        let hiddenState: HiddenState
        switch resolution {
        case let .movable(resolvedPlan, resolvedState):
            plan = resolvedPlan
            isMovable = true
            hiddenState = resolvedState
        case let .alreadyHidden(resolvedPlan, resolvedState):
            plan = resolvedPlan
            isMovable = false
            hiddenState = resolvedState
        case .unavailable:
            return
        }
        let frameEntry = (pid: entry.pid, windowId: entry.windowId)
        let deferKeepAlive = entry.ruleEffects.exemptFromParkingOcclusion
            || controller.workspaceManager.hasParkingOcclusionExemptWindows
            || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
        if deferKeepAlive {
            controller.keepAliveReconciliationDeferralDepth += 1
        }
        controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
        controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide")
        controller.axManager.suppressFrameWrites([frameEntry])
        applyParkPositionPlans([plan], movablePlans: isMovable ? [plan] : [], animationTick: false)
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
        let options = HideBatchOptions(
            reason: reason,
            isAnimationTick: isAnimationTick,
            preserveWorkspaceInactive: preserveWorkspaceInactive,
            trustsKnownFrames: trustsKnownFrames
        )
        let keepAliveContext = makeHideBatchKeepAliveContext(
            for: targets,
            reason: reason,
            controller: controller
        )
        if keepAliveContext != nil {
            controller.keepAliveReconciliationDeferralDepth += 1
        }

        let batchPlans = collectHideBatchPlans(
            for: targets,
            options: options,
            observationEpoch: observationEpoch,
            keepAliveContext: keepAliveContext,
            controller: controller
        )

        if !batchPlans.hiddenJobs.isEmpty {
            controller.axManager.cancelPendingFrameJobs(batchPlans.hiddenJobs, reason: "hide-batch")
            controller.axManager.suppressFrameWrites(batchPlans.hiddenJobs)
        }
        beforeParking()
        if !batchPlans.parkPlans.isEmpty {
            applyParkPositionPlans(
                batchPlans.parkPlans, movablePlans: batchPlans.movableParkPlans,
                animationTick: isAnimationTick && !requiresNativePark, afterFrameWritesOf: awaitedWindowIds,
                waitsForPositionWrites: reason == .layoutTransient
            )
        }
        finalizeHideBatchKeepAlive(
            batchHasExemptTarget: keepAliveContext?.batchHasExemptTarget,
            controller: controller
        )
    }

    @inline(__always)
    private func collectHideBatchPlans(
        for targets: [HideTarget],
        options: HideBatchOptions,
        observationEpoch: ParkBoundsObservationEpoch?,
        keepAliveContext: HideBatchKeepAliveContext?,
        controller: borrowing WMController
    ) -> HideBatchPlans {
        var batchPlans = HideBatchPlans()
        batchPlans.hiddenJobs.reserveCapacity(targets.count)
        batchPlans.parkPlans.reserveCapacity(targets.count)
        batchPlans.movableParkPlans.reserveCapacity(targets.count)

        let eligibleForBounds = !options.isAnimationTick && !options.trustsKnownFrames
        withTerminalHideBounds(for: targets, eligible: eligibleForBounds) { bounds in
            let execution = HideBatchExecutionContext(
                options: options,
                observationEpoch: observationEpoch,
                bounds: bounds,
                keepAlive: keepAliveContext
            )
            for target in targets {
                appendHideBatchTarget(
                    target,
                    context: execution,
                    into: &batchPlans,
                    controller: controller
                )
            }
        }
        return batchPlans
    }

    @inline(__always)
    private func appendHideBatchTarget(
        _ target: borrowing HideTarget,
        context: borrowing HideBatchExecutionContext,
        into batchPlans: inout HideBatchPlans,
        controller: borrowing WMController
    ) {
        let options = context.options
        if target.entry.target.hostedMetadata != nil,
           routeHostedHide(target, reason: options.reason, preserveInactive: options.preserveWorkspaceInactive)
        {
            return
        }
        let observation = parkBoundsObservation(
            for: target,
            epoch: context.observationEpoch,
            controller: controller
        )
        let observedFrame = parkFrame(
            target.entry.token,
            matching: observation,
            in: context.bounds,
            controller: controller
        )
        let activeKeepAlivePlan: KeepAliveParkingPlan? = context.keepAlive?.plan
        if options.reason == .workspaceInactive, observation != nil, let observedFrame,
           isSettledWorkspaceInactivePark(
               target: target,
               reusableFrame: observedFrame,
               keepAlivePlan: activeKeepAlivePlan,
               controller: controller
           )
        {
            return
        }
        batchPlans.hiddenJobs.append((target.entry.pid, target.entry.windowId))
        let resolution = resolveHideOperation(
            for: target.entry,
            monitor: target.monitor, side: target.side,
            reason: options.reason,
            animationTick: options.isAnimationTick,
            trustsKnownFrames: options.trustsKnownFrames,
            preserveWorkspaceInactive: options.preserveWorkspaceInactive,
            observedFrame: observedFrame,
            observingParkBounds: observation,
            keepAlivePlan: activeKeepAlivePlan,
            batchKeepAliveOverrides: context.keepAlive?.overrides,
            controller: controller
        )
        recordHideBatchResolution(resolution, for: target.entry.token, into: &batchPlans, controller: controller)
    }

    @inline(__always)
    private func recordHideBatchResolution(
        _ resolution: HideOperationResolution,
        for token: WindowToken,
        into batchPlans: inout HideBatchPlans,
        controller: borrowing WMController
    ) {
        switch resolution {
        case let .movable(movePlan, hiddenState):
            controller.workspaceManager.setHiddenState(hiddenState, for: token)
            batchPlans.parkPlans.append(movePlan)
            batchPlans.movableParkPlans.append(movePlan)
        case let .alreadyHidden(plan, hiddenState):
            controller.workspaceManager.setHiddenState(hiddenState, for: token)
            batchPlans.parkPlans.append(plan)
        case .unavailable:
            break
        }
    }
}
