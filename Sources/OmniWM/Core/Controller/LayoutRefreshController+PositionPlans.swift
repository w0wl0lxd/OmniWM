// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
extension LayoutRefreshController {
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
