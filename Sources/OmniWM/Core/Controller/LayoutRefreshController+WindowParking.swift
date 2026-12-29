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

    private struct DisplacedParkedWindow {
        let token: WindowToken
        let target: ParkedMonitorTarget
        let frame: CGRect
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
        let candidates = parkedKeepAliveReconcileCandidates(
            excluding: excludedTokens,
            priorExemptTokens: priorExemptTokens,
            checkAllParked: checkAllParked,
            hasReservations: hasReservations,
            manager: manager
        )
        guard !candidates.isEmpty else { return }

        let preferredSides = preferredHideSides(for: manager.monitors)
        var displaced: [DisplacedParkedWindow] = []
        for entry in candidates {
            if let item = displacedParkedWindow(
                for: entry,
                activePlan: activePlan,
                preferredSides: preferredSides,
                controller: controller
            ) {
                displaced.append(item)
            }
        }

        guard !displaced.isEmpty else { return }
        controller.axEventHandler.frameObservations.parkedWindowGeometryRevision &+= 1
        for item in displaced {
            guard let entry = manager.entry(for: item.token), entry.hiddenState != nil else { continue }
            hideWindow(
                entry,
                monitor: item.target.monitor,
                side: item.target.side,
                reason: item.target.reason,
                observedFrame: item.frame,
                reconcileKeepAliveSiblings: false
            )
        }
    }

    @inline(__always)
    private func parkedKeepAliveReconcileCandidates(
        excluding excludedTokens: Set<WindowToken>,
        priorExemptTokens: Set<WindowToken>,
        checkAllParked: Bool,
        hasReservations: Bool,
        manager: borrowing WorkspaceManager
    ) -> [WindowState] {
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
        return candidates
    }

    @inline(__always)
    private func displacedParkedWindow(
        for entry: WindowState,
        activePlan: KeepAliveParkingPlan,
        preferredSides: [Monitor.ID: HideSide],
        controller: WMController
    ) -> DisplacedParkedWindow? {
        let manager = controller.workspaceManager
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
            return nil
        }
        let expectedOrigin = expectedKeepAliveParkOrigin(
            for: entry,
            frame: frame,
            target: resolved,
            activePlan: activePlan,
            controller: controller
        )
        let moveEpsilon: CGFloat = 0.01
        guard let expectedOrigin,
              abs(frame.origin.x - expectedOrigin.x) >= moveEpsilon
              || abs(frame.origin.y - expectedOrigin.y) >= moveEpsilon
        else {
            return nil
        }
        return DisplacedParkedWindow(token: entry.token, target: resolved, frame: frame)
    }

    @inline(__always)
    private func expectedKeepAliveParkOrigin(
        for entry: borrowing WindowState,
        frame: CGRect,
        target: ParkedMonitorTarget,
        activePlan: KeepAliveParkingPlan,
        controller: WMController
    ) -> CGPoint? {
        if entry.ruleEffects.exemptFromParkingOcclusion,
           let origin = activePlan.placementsByToken[entry.token]?.origin
        {
            return origin
        }
        return liveFrameHideOrigin(
            for: frame,
            token: entry.token,
            isKeepAliveExempt: entry.ruleEffects.exemptFromParkingOcclusion,
            monitor: target.monitor,
            side: target.side,
            reason: target.reason,
            controller: controller,
            keepAlivePlan: activePlan
        )
    }
}
