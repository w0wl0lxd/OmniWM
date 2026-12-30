// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension LayoutRefreshController {
    struct ParkedMonitorTarget {
        let monitor: Monitor
        let side: HideSide
        let reason: HideReason
    }

    private struct LiveFrameKeepAliveRequest {
        let frame: CGRect
        let token: WindowToken?
        let isKeepAliveExempt: Bool
        let target: ParkedMonitorTarget
        let keepAlivePlan: KeepAliveParkingPlan?
    }

    func currentKeepAliveParkingPlan() -> KeepAliveParkingPlan {
        keepAliveParkingPlan(overrides: [])
    }

    func isCurrentlyRevealing(windowId: Int) -> Bool {
        hasPendingRevealTransaction(for: windowId)
            || dwindleHandler.groupReveals.pendingGroupRevealTransactionId(for: windowId) != nil
    }

    func keepAliveParkingPlan(overrides: [PendingKeepAliveOverride]) -> KeepAliveParkingPlan {
        guard let controller,
              hasKeepAliveExemptCandidate(overrides: overrides, controller: controller)
        else {
            return .empty
        }

        let candidates = collectKeepAliveParkingCandidates(
            overrides: overrides,
            controller: controller
        )
        return KeepAliveParkingPlan.resolve(
            candidates: candidates,
            monitors: controller.workspaceManager.hiddenPlacementMonitors,
            obstacles: parkingObstacles,
            baseReveal: Self.hiddenWindowEdgeRevealEpsilon
        )
    }

    @inline(__always)
    private func hasKeepAliveExemptCandidate(
        overrides: [PendingKeepAliveOverride],
        controller: borrowing WMController
    ) -> Bool {
        if overrides.isEmpty, !controller.workspaceManager.hasParkingOcclusionExemptWindows {
            return false
        }
        if overrides.contains(where: { $0.entry.ruleEffects.exemptFromParkingOcclusion && $0.entry.axRef != nil }) {
            return true
        }
        guard controller.workspaceManager.hasParkingOcclusionExemptWindows else {
            return false
        }
        var foundExempt = false
        controller.workspaceManager.windowQueries.forEachEntry(&foundExempt) { found, entry in
            if !found, entry.ruleEffects.exemptFromParkingOcclusion, entry.axRef != nil {
                found = true
            }
        }
        return foundExempt
    }

    private func collectKeepAliveParkingCandidates(
        overrides: [PendingKeepAliveOverride],
        controller: borrowing WMController
    ) -> [KeepAliveParkingCandidate] {
        var overridesByToken: [WindowToken: PendingKeepAliveOverride] = [:]
        overridesByToken.reserveCapacity(overrides.count)
        for override in overrides {
            overridesByToken[override.entry.token] = override
        }

        let preferredSides = preferredHideSides(for: controller.workspaceManager.monitors)
        var existingEntries: [WindowState] = []
        controller.workspaceManager.windowQueries.forEachEntry(&existingEntries) { matches, entry in
            guard entry.ruleEffects.exemptFromParkingOcclusion, entry.axRef != nil else { return }
            matches.append(entry)
        }

        var candidates: [KeepAliveParkingCandidate] = []
        for entry in existingEntries {
            if let override = overridesByToken.removeValue(forKey: entry.token) {
                appendKeepAliveOverrideCandidate(override, into: &candidates, controller: controller)
            } else if let resolved = keepAliveCandidateTarget(
                for: entry,
                preferredSides: preferredSides,
                controller: controller
            ), let candidate = makeKeepAliveParkingCandidate(
                entry: entry,
                target: resolved,
                frameOverride: nil,
                controller: controller
            ) {
                candidates.append(candidate)
            }
        }
        for override in overrides where overridesByToken[override.entry.token] != nil {
            appendKeepAliveOverrideCandidate(override, into: &candidates, controller: controller)
        }
        return candidates
    }

    @inline(__always)
    private func appendKeepAliveOverrideCandidate(
        _ override: PendingKeepAliveOverride,
        into candidates: inout [KeepAliveParkingCandidate],
        controller: borrowing WMController
    ) {
        let target = ParkedMonitorTarget(
            monitor: override.monitor,
            side: override.side,
            reason: override.reason
        )
        if let candidate = makeKeepAliveParkingCandidate(
            entry: override.entry,
            target: target,
            frameOverride: override.frameOverride,
            controller: controller
        ) {
            candidates.append(candidate)
        }
    }

    @inline(__always)
    private func makeKeepAliveParkingCandidate(
        entry: borrowing WindowState,
        target: ParkedMonitorTarget,
        frameOverride: CGRect?,
        controller: borrowing WMController
    ) -> KeepAliveParkingCandidate? {
        guard isEligibleForKeepAliveCandidate(entry, controller: controller),
              let frame = resolveKeepAliveCandidateFrame(
                  for: entry,
                  frameOverride: frameOverride,
                  controller: controller
              )
        else {
            return nil
        }
        let (requestedEdge, orthogonalOrigin) = hideAxisParameters(
            for: frame,
            monitor: target.monitor,
            side: target.side,
            reason: target.reason,
            controller: controller
        )
        return KeepAliveParkingCandidate(
            token: entry.token,
            admission: entry.admission,
            monitor: HiddenPlacementMonitorContext(target.monitor),
            requestedEdge: requestedEdge,
            preferredOrthogonalOrigin: orthogonalOrigin,
            size: frame.size
        )
    }

    @inline(__always)
    private func isEligibleForKeepAliveCandidate(
        _ entry: borrowing WindowState,
        controller: borrowing WMController
    ) -> Bool {
        guard entry.ruleEffects.exemptFromParkingOcclusion,
              entry.axRef != nil,
              entry.layoutReason == .standard,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry),
              !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
              !controller.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId),
              !controller.isManagedWindowSuspendedForNativeFullscreen(entry.token)
        else {
            return false
        }
        return true
    }

    @inline(__always)
    private func resolveKeepAliveCandidateFrame(
        for entry: borrowing WindowState,
        frameOverride: CGRect?,
        controller: borrowing WMController
    ) -> CGRect? {
        let windowId = entry.windowId
        let token = entry.token
        let axRef = entry.axRef
        let axManager = controller.axManager
        var resolvedFrame = frameOverride
        if resolvedFrame == nil, entry.hiddenState != nil {
            resolvedFrame = axManager.parkTargetFrame(for: windowId)
        }
        if resolvedFrame == nil {
            resolvedFrame = axManager.knownFrame(for: windowId)
        }
        if resolvedFrame == nil {
            resolvedFrame = fastFrame(for: token, axRef: axRef)
        }
        if resolvedFrame == nil {
            resolvedFrame = axManager.lastAppliedFrame(for: windowId)
        }
        if resolvedFrame == nil {
            resolvedFrame = entry.observedState.frame
        }
        if resolvedFrame == nil, let axRef {
            resolvedFrame = try? AXWindowService.frame(axRef)
        }
        guard let frame = resolvedFrame, frame.size.hasFinitePositiveDimensions() else {
            return nil
        }
        return frame
    }

    private func keepAliveCandidateTarget(
        for entry: borrowing WindowState,
        preferredSides: [Monitor.ID: HideSide],
        controller: borrowing WMController
    ) -> ParkedMonitorTarget? {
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
        return ParkedMonitorTarget(
            monitor: monitor,
            side: preferredSides[monitor.id] ?? .right,
            reason: .workspaceInactive
        )
    }

    func parkedMonitorAndSide(
        for entry: borrowing WindowState,
        hiddenState: borrowing HiddenState,
        preferredSides: [Monitor.ID: HideSide],
        controller: borrowing WMController
    ) -> ParkedMonitorTarget? {
        let workspaceId = entry.workspaceId
        switch hiddenState.reason {
        case .workspaceInactive:
            guard let monitor = controller.workspaceManager.monitor(for: workspaceId),
                  controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id != workspaceId
            else { return nil }
            return ParkedMonitorTarget(
                monitor: monitor,
                side: preferredSides[monitor.id] ?? .right,
                reason: .workspaceInactive
            )
        case let .layoutTransient(side):
            guard !isCurrentlyRevealing(windowId: entry.windowId),
                  let monitor = controller.workspaceManager.monitor(for: workspaceId)
            else { return nil }
            return ParkedMonitorTarget(monitor: monitor, side: side, reason: .layoutTransient)
        case .scratchpad:
            guard !isCurrentlyRevealing(windowId: entry.windowId),
                  let monitor = scratchpadParkedMonitor(
                      referenceMonitorId: hiddenState.referenceMonitorId,
                      workspaceId: workspaceId,
                      controller: controller
                  )
            else { return nil }
            return ParkedMonitorTarget(
                monitor: monitor,
                side: preferredSides[monitor.id] ?? .right,
                reason: .scratchpad
            )
        }
    }

    @inline(__always)
    private func scratchpadParkedMonitor(
        referenceMonitorId: Monitor.ID?,
        workspaceId: WorkspaceDescriptor.ID,
        controller: borrowing WMController
    ) -> Monitor? {
        if let referenceMonitorId,
           let referenceMonitor = controller.workspaceManager.monitor(byId: referenceMonitorId)
        {
            return referenceMonitor
        }
        if let workspaceMonitor = controller.workspaceManager.monitor(for: workspaceId) {
            return workspaceMonitor
        }
        return controller.workspaceManager.monitors.first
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

    @inline(__always)
    func liveFrameHideOrigin(
        for frame: CGRect,
        token: WindowToken? = nil,
        isKeepAliveExempt: Bool = false,
        monitor: borrowing Monitor,
        side: HideSide,
        reason: HideReason,
        controller: borrowing WMController,
        keepAlivePlan: KeepAliveParkingPlan? = nil
    ) -> CGPoint? {
        let reservations: [ParkingEdgeReservationKey: ParkingEdgeKeepAliveReservation]?
        if isKeepAliveExempt || keepAlivePlan != nil || controller.workspaceManager.hasParkingOcclusionExemptWindows {
            let request = LiveFrameKeepAliveRequest(
                frame: frame,
                token: token,
                isKeepAliveExempt: isKeepAliveExempt,
                target: ParkedMonitorTarget(monitor: copy monitor, side: side, reason: reason),
                keepAlivePlan: keepAlivePlan
            )
            let keepAliveResolution = resolveLiveFrameKeepAlive(
                request: request,
                controller: controller
            )
            if let directOrigin = keepAliveResolution.directOrigin {
                return directOrigin
            }
            reservations = keepAliveResolution.reservations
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

    @inline(__always)
    private func resolveLiveFrameKeepAlive(
        request: borrowing LiveFrameKeepAliveRequest,
        controller: borrowing WMController
    ) -> (
        directOrigin: CGPoint?,
        reservations: [ParkingEdgeReservationKey: ParkingEdgeKeepAliveReservation]?
    ) {
        guard request.isKeepAliveExempt
            || request.keepAlivePlan != nil
            || controller.workspaceManager.hasParkingOcclusionExemptWindows
        else {
            return (nil, nil)
        }
        if request.isKeepAliveExempt, let token = request.token {
            let plan = exemptKeepAlivePlan(
                for: token,
                frame: request.frame,
                target: request.target,
                keepAlivePlan: request.keepAlivePlan,
                controller: controller
            )
            if let placement = plan.placementsByToken[token] {
                return (placement.origin, nil)
            }
            return (nil, plan.reservationsByEdge.isEmpty ? nil : plan.reservationsByEdge)
        }
        let activePlan = request.keepAlivePlan ?? currentKeepAliveParkingPlan()
        return (nil, activePlan.reservationsByEdge.isEmpty ? nil : activePlan.reservationsByEdge)
    }

    @inline(__always)
    private func exemptKeepAlivePlan(
        for token: WindowToken,
        frame: CGRect,
        target: ParkedMonitorTarget,
        keepAlivePlan: KeepAliveParkingPlan?,
        controller: borrowing WMController
    ) -> KeepAliveParkingPlan {
        if let keepAlivePlan {
            return keepAlivePlan
        }
        if let entry = controller.workspaceManager.entry(for: token) {
            return keepAliveParkingPlan(
                overrides: [
                    PendingKeepAliveOverride(
                        entry: entry,
                        monitor: target.monitor,
                        side: target.side,
                        reason: target.reason,
                        frameOverride: frame
                    )
                ]
            )
        }
        return currentKeepAliveParkingPlan()
    }
}
