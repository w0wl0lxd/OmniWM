// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
extension LayoutRefreshController {
    struct WindowPositionPlan {
        let entry: WindowState
        let frame: CGRect
        var forcesVisibleAXWrite: Bool = false
    }

    func updateParkingObstacles(_ displays: [ExternalDisplayBounds]) {
        guard parkingObstacles != displays else { return }
        parkingObstacles = displays
        guard let controller else { return }
        let manager = controller.workspaceManager
        if let engine = manager.niriEngine {
            manager.withEngineMutationScope { engine.withholdDisplays(displays) }
            requestRelayout(reason: .monitorSettingsChanged)
        }
        if !displays.isEmpty {
            controller.axEventHandler.frameObservations.parkedWindowGeometryRevision &+= 1
            var displaced: [(WindowToken, CGRect)] = []
            manager.windowQueries.forEachEntry(&displaced) { matches, entry in
                guard entry.hiddenState != nil, entry.axRef != nil,
                      let frame = controller.axManager.parkTargetFrame(for: entry.windowId),
                      displays.contains(where: { $0.appKit.intersects(frame) })
                else { return }
                matches.append((entry.token, frame))
            }
            controller.withKeepAliveReconciliationDeferred {
                for (token, frame) in displaced {
                    guard let entry = manager.entry(for: token), let hidden = entry.hiddenState,
                          let monitor = manager.monitor(for: entry.workspaceId),
                          !manager.isWindowSuppressedByMacOS(entry),
                          !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
                          !manager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId),
                          !controller.isManagedWindowSuspendedForNativeFullscreen(token)
                    else { continue }
                    let reason: HideReason = switch hidden.reason {
                    case .scratchpad: .scratchpad
                    case .layoutTransient: .layoutTransient
                    case .workspaceInactive: .workspaceInactive
                    }
                    hideWindow(
                        entry,
                        monitor: monitor,
                        side: hidden.offscreenSide ?? preferredHideSide(for: monitor),
                        reason: reason,
                        observedFrame: frame,
                        reconcileKeepAliveSiblings: false
                    )
                }
            }
        }
        reconcileKeepAliveState()
    }

    func repairWorkspaceInactivePark(for entry: WindowState, observedFrame: CGRect) {
        guard let controller,
              entry.layoutReason == .standard,
              let verifiedFrame = controller.axManager.verifiedParkFrame(for: entry.windowId),
              !observedFrame.approximatelyEqual(to: verifiedFrame, tolerance: FrameTolerance.frameWrite),
              let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id != entry.workspaceId
        else { return }

        controller.axManager.markParkPending(for: entry.windowId, pid: entry.pid)

        guard !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
              !controller.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId)
        else { return }

        hideWindow(
            entry,
            monitor: monitor,
            side: preferredHideSide(for: monitor),
            reason: .workspaceInactive,
            observedFrame: observedFrame
        )
    }

    func repairLayoutTransientPark(after result: AXFrameApplyResult) {
        switch result.writeResult.failureReason {
        case nil,
             .verificationMismatch,
             .positionWriteFailed:
            break
        default:
            return
        }
        guard let controller,
              let observedFrame = result.writeResult.observedFrame,
              !observedFrame.size.isWithinFrameTolerance(of: result.targetFrame.size),
              let entry = controller.workspaceManager.entry(for: WindowToken(
                  pid: result.pid,
                  windowId: result.windowId
              )),
              let axRef = entry.axRef,
              sameAXWindowIdentity(axRef, result.expectedWindow),
              let side = entry.hiddenState?.offscreenSide
        else { return }
        repairLayoutTransientPark(for: entry, side: side, observedFrame: observedFrame)
    }

    func repairLayoutTransientPark(
        for entry: WindowState,
        side: HideSide,
        observedFrame: CGRect
    ) {
        guard let controller,
              entry.layoutReason == .standard,
              let parkFrame = controller.axManager.parkTargetFrame(for: entry.windowId),
              let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == entry.workspaceId,
              let parkOrigin = liveFrameHideOrigin(
                  for: observedFrame,
                  token: entry.token,
                  isKeepAliveExempt: entry.ruleEffects.exemptFromParkingOcclusion,
                  monitor: monitor,
                  side: side,
                  reason: .layoutTransient,
                  controller: controller
              ),
              !observedFrame.size.isWithinFrameTolerance(of: parkFrame.size) || !observedFrame.approximatelyEqual(
                  to: CGRect(origin: parkOrigin, size: observedFrame.size),
                  tolerance: FrameTolerance.frameWrite
              ),
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
              !controller.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId)
        else { return }

        hideWindow(
            entry,
            monitor: monitor,
            side: side,
            reason: .layoutTransient,
            observedFrame: observedFrame
        )
    }

    @discardableResult
    func reconcileKeepAliveState(
        excluding excludedTokens: Set<WindowToken> = [],
        force: Bool = false,
        requestRelayoutIfNeeded: Bool = true
    ) -> Set<WorkspaceDescriptor.ID> {
        guard let controller,
              !controller.isReconcilingKeepAliveParking,
              controller.keepAliveReconciliationDeferralDepth == 0
        else {
            return []
        }
        if !force,
           !controller.workspaceManager.hasParkingOcclusionExemptWindows,
           controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty,
           controller.lastKeepAliveClearanceByMonitor.isEmpty
        {
            return []
        }
        controller.isReconcilingKeepAliveParking = true
        defer { controller.isReconcilingKeepAliveParking = false }

        let previousPlan = controller.lastReconciledKeepAlivePlan
        let plan = currentKeepAliveParkingPlan()
        let planChanged = force || plan != previousPlan
        controller.lastReconciledKeepAlivePlan = plan
        if planChanged {
            reconcileParkedWindowsForKeepAlivePlan(
                excluding: excludedTokens,
                plan: plan,
                previousPlan: previousPlan,
                checkAllParked: force
            )
            controller.surfaceReconciler.noteInvalidation(.full)
        }
        return controller.reconcileKeepAliveLayoutClearance(
            using: plan,
            requestRelayoutIfNeeded: requestRelayoutIfNeeded
        )
    }

    func reconcileParkedWindowsForKeepAlivePlan(
        excluding excludedTokens: Set<WindowToken> = [],
        plan: KeepAliveParkingPlan? = nil,
        previousPlan: KeepAliveParkingPlan? = nil,
        checkAllParked: Bool = false
    ) {
        guard let controller else { return }
        let activePlan = plan ?? currentKeepAliveParkingPlan()
        let priorExemptTokens = Set((previousPlan ?? controller.lastReconciledKeepAlivePlan).placementsByToken.keys)
        let hasReservations = !activePlan.reservationsByEdge.isEmpty
        guard checkAllParked
            || !activePlan.placementsByToken.isEmpty
            || !priorExemptTokens.isEmpty
            || hasReservations
        else { return }

        let manager = controller.workspaceManager
        let preferredSides = preferredHideSides(for: manager.monitors)
        var candidates: [WindowState] = []
        manager.windowQueries.forEachEntry(&candidates) { matches, entry in
            guard !excludedTokens.contains(entry.token),
                  entry.hiddenState != nil,
                  entry.axRef != nil,
                  entry.layoutReason == .standard,
                  checkAllParked
                  || entry.ruleEffects.exemptFromParkingOcclusion
                  || priorExemptTokens.contains(entry.token)
                  || hasReservations
            else { return }
            matches.append(entry)
        }
        guard !candidates.isEmpty else { return }

        let moveEpsilon: CGFloat = 0.01
        var displaced: [(token: WindowToken, monitor: Monitor, side: HideSide, reason: HideReason, frame: CGRect)] = []
        for entry in candidates {
            guard let hiddenState = entry.hiddenState,
                  !manager.isWindowSuppressedByMacOS(entry),
                  !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
                  !manager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId),
                  !controller.isManagedWindowSuspendedForNativeFullscreen(entry.token),
                  let resolved = parkedMonitorAndSide(
                      for: entry,
                      hiddenState: hiddenState,
                      preferredSides: preferredSides,
                      controller: controller
                  ),
                  let frame = controller.axManager.parkTargetFrame(for: entry.windowId)
                  ?? fastFrame(for: entry.token, axRef: entry.axRef)
                  ?? controller.axManager.lastAppliedFrame(for: entry.windowId)
            else {
                continue
            }
            let expectedOrigin: CGPoint? = if entry.ruleEffects.exemptFromParkingOcclusion {
                activePlan.placementsByToken[entry.token]?.origin ?? liveFrameHideOrigin(
                    for: frame,
                    token: entry.token,
                    isKeepAliveExempt: true,
                    monitor: resolved.monitor,
                    side: resolved.side,
                    reason: resolved.reason,
                    controller: controller,
                    keepAlivePlan: activePlan
                )
            } else {
                liveFrameHideOrigin(
                    for: frame,
                    token: entry.token,
                    isKeepAliveExempt: false,
                    monitor: resolved.monitor,
                    side: resolved.side,
                    reason: resolved.reason,
                    controller: controller,
                    keepAlivePlan: activePlan
                )
            }
            guard let expectedOrigin,
                  abs(frame.origin.x - expectedOrigin.x) >= moveEpsilon
                  || abs(frame.origin.y - expectedOrigin.y) >= moveEpsilon
            else {
                continue
            }
            displaced.append((entry.token, resolved.monitor, resolved.side, resolved.reason, frame))
        }

        guard !displaced.isEmpty else { return }
        controller.axEventHandler.frameObservations.parkedWindowGeometryRevision &+= 1
        for item in displaced {
            guard let entry = manager.entry(for: item.token), entry.hiddenState != nil else { continue }
            hideWindow(
                entry,
                monitor: item.monitor,
                side: item.side,
                reason: item.reason,
                observedFrame: item.frame,
                reconcileKeepAliveSiblings: false
            )
        }
    }

    private func externalPositionPlans(_ plans: [WindowPositionPlan], hidingNative: Bool) -> [WindowPositionPlan] {
        guard let controller else { return [] }
        return plans.filter { plan in
            guard plan.entry.axRef != nil else {
                if !hidingNative { controller.shellAppWindowManager.setFrame(plan.frame, for: plan.entry.token) }
                controller.shellAppWindowManager.setHidden(hidingNative, for: plan.entry.token)
                return false
            }
            return !controller.workspaceManager.isWindowSuppressedByMacOS(plan.entry.token)
        }
    }

    @discardableResult
    func applyPositionPlans(
        _ plans: [WindowPositionPlan],
        deferringVisibleAXFor deferredTokens: Set<WindowToken> = []
    ) -> Set<WindowToken> {
        guard let controller, !plans.isEmpty else { return [] }
        let plans = externalPositionPlans(plans, hidingNative: false)
        guard !plans.isEmpty else { return [] }

        var requiresVisibleAXTokens = controller.axManager.cancelParkFrameJobs(
            plans.map { (pid: $0.entry.pid, windowId: $0.entry.windowId) },
            reason: "revealed"
        )
        for plan in plans where plan.forcesVisibleAXWrite
            || controller.axManager.inactiveWorkspaceWindowIds.contains(plan.entry.windowId)
        {
            requiresVisibleAXTokens.insert(plan.entry.token)
        }
        controller.axManager.applyPositionsViaSkyLight(
            plans.map { SkyLightPositionTarget(token: $0.entry.token, frame: $0.frame) },
            allowInactive: true
        )
        let visibleFrames = plans.compactMap { plan -> AXFrameApplicationTarget? in
            guard let axRef = plan.entry.axRef, requiresVisibleAXTokens.contains(plan.entry.token) else { return nil }
            if deferredTokens.contains(plan.entry.token) {
                return nil
            }
            controller.axManager.markWindowActive(plan.entry.windowId)
            controller.axManager.forceApplyNextFrame(for: plan.entry.windowId)
            return .init(pid: plan.entry.pid, window: axRef, frame: plan.frame)
        }
        if !visibleFrames.isEmpty {
            controller.axManager.unsuppressFrameWrites(
                visibleFrames.map { (pid: $0.pid, windowId: $0.windowId) }
            )
            controller.axManager.applyFramesParallel(visibleFrames)
        }
        requiresVisibleAXTokens.formIntersection(deferredTokens)
        return requiresVisibleAXTokens
    }

    private func externalFrameTarget(for plan: borrowing WindowPositionPlan) -> AXFrameApplicationTarget? {
        guard let axRef = plan.entry.axRef else { return nil }
        return AXFrameApplicationTarget(pid: plan.entry.pid, window: axRef, frame: plan.frame)
    }

    private func awaitedFrameWriteChangesSize(for windowId: Int) -> Bool {
        guard let controller, controller.axManager.isAwaitingFrameWrite(windowId) else { return false }
        guard let entry = controller.workspaceManager.entry(forWindowId: windowId),
              let currentSize = fastFrame(for: entry.token, axRef: entry.axRef)?.size
        else { return true }
        return controller.axManager.hasPendingFrameSizeChange(for: windowId, comparedTo: currentSize)
    }

    private static func movableWindowIds(in targets: [SkyLightPositionTarget]) -> Set<Int> {
        var ids: Set<Int> = []
        ids.reserveCapacity(targets.count)
        for target in targets {
            ids.insert(target.token.windowId)
        }
        return ids
    }

    func applyParkPositionPlans(
        _ plans: [WindowPositionPlan],
        movablePlans: [WindowPositionPlan],
        animationTick: Bool,
        afterFrameWritesOf awaitedWindowIds: Set<Int> = [],
        waitsForPositionWrites: Bool = false
    ) {
        guard let controller, !plans.isEmpty else { return }
        let plans = externalPositionPlans(plans, hidingNative: true)
        guard !plans.isEmpty else { return }
        let movableTargets = movablePlans.indices.compactMap { index -> SkyLightPositionTarget? in
            let token = movablePlans[index].entry.token
            guard !controller.workspaceManager.isWindowSuppressedByMacOS(token),
                  movablePlans[index].entry.axRef != nil else { return nil }
            return SkyLightPositionTarget(token: token, frame: movablePlans[index].frame)
        }

        if animationTick {
            for index in plans.indices {
                guard let axRef = plans[index].entry.axRef else { continue }
                controller.axManager.markParkPending(.init(
                    pid: plans[index].entry.pid,
                    window: axRef,
                    frame: plans[index].frame
                ))
            }
        } else {
            for target in movableTargets
                where controller.axManager.verifiedParkFrame(for: target.token.windowId) != nil
            {
                controller.axManager.markParkPending(for: target.token.windowId, pid: target.token.pid)
            }
        }

        let waitsForFrameWrites = waitsForPositionWrites
            ? awaitedWindowIds.contains(where: controller.axManager.isAwaitingFrameWrite)
            : awaitedWindowIds.contains { awaitedFrameWriteChangesSize(for: $0) }
        if !movableTargets.isEmpty, !waitsForFrameWrites {
            controller.axManager.applyPositionsViaSkyLight(movableTargets, allowInactive: true, tracingPark: true)
        }

        Self.recordParkIntents(plans, animationTick: animationTick, axManager: controller.axManager)
        if animationTick { return }

        controller.axManager.applyParkFramesParallel(
            plans.indices.compactMap { externalFrameTarget(for: plans[$0]) },
            afterFrameWritesOf: awaitedWindowIds,
            movingViaSkyLight: waitsForFrameWrites ? Self.movableWindowIds(in: movableTargets) : nil
        )
    }

    private static func recordParkIntents(_ plans: [WindowPositionPlan], animationTick: Bool, axManager: AXManager) {
        guard animationTick || FrameApplyTrace.shared.isActive else { return }
        for index in plans.indices {
            let token = plans[index].entry.token
            let frame = plans[index].frame
            if animationTick {
                axManager.recordSkyLightMove(windowId: token.windowId, origin: frame.origin)
            }
            FrameApplyTrace.recordEvent(
                pid: token.pid,
                windowId: token.windowId,
                outcome: animationTick ? "outcome=sls-park-intent/animation" : "outcome=sls-park-intent/settled",
                target: frame
            )
        }
    }
}
