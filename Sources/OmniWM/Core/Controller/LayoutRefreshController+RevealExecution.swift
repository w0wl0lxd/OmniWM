// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    @discardableResult
    func unhideWindow(
        _ entry: WindowState,
        monitor: Monitor,
        onSuccess: PostLayoutAction? = nil,
        revealGroupId: UInt64? = nil
    ) -> Bool {
        guard let controller else { return false }
        guard let hiddenState = controller.workspaceManager.hiddenState(for: entry.token) else {
            if entry.target.hostedMetadata != nil {
                return controller.shellAppWindowManager.setHidden(false, for: entry.token)
            }
            if controller.axManager.pendingParkWindowIds.contains(entry.windowId),
               let frame = fastFrame(for: entry.token, axRef: entry.axRef)
               ?? controller.axManager.lastAppliedFrame(for: entry.windowId)
            {
                applyPositionPlans([WindowPositionPlan(entry: entry, frame: frame)])
            } else {
                controller.axManager.unsuppressFrameWrites([(entry.pid, entry.windowId)])
            }
            return true
        }
        guard hiddenState.workspaceInactive else { return false }

        return executeHiddenReveal(
            entry,
            monitor: monitor,
            hiddenState: hiddenState,
            onSuccess: onSuccess,
            revealGroupId: revealGroupId
        )
    }

    @discardableResult
    func restoreScratchpadWindow(
        _ entry: WindowState,
        monitor: Monitor,
        onSuccess: PostLayoutAction? = nil,
        revealGroupId: UInt64? = nil
    ) -> Bool {
        guard let controller,
              let hiddenState = controller.workspaceManager.hiddenState(for: entry.token),
              hiddenState.isScratchpad
        else {
            return false
        }

        return executeHiddenReveal(
            entry,
            monitor: monitor,
            hiddenState: hiddenState,
            onSuccess: onSuccess,
            revealGroupId: revealGroupId
        )
    }

    func executeHiddenReveal(
        _ entry: WindowState,
        monitor: Monitor,
        hiddenState: HiddenState,
        onSuccess: PostLayoutAction? = nil,
        revealGroupId: UInt64? = nil
    ) -> Bool {
        guard let controller else { return false }
        let entry = controller.workspaceManager.entry(for: entry.token) ?? entry
        let reveal = HiddenRevealContext(
            entry: entry, monitor: monitor, hiddenState: hiddenState,
            onSuccess: onSuccess, revealGroupId: revealGroupId,
            frameEntry: [(entry.pid, entry.windowId)]
        )
        switch revealOperation(for: entry, monitor: monitor, hiddenState: hiddenState, controller: controller) {
        case .none:
            guard hiddenState.workspaceInactive else {
                if entry.axRef != nil { controller.axManager.suppressFrameWrites(reveal.frameEntry) }
                return false
            }
            prepareImmediateReveal(reveal, controller: controller)
            completeImmediateReveal(reveal, controller: controller)
            return true
        case let .positionPlan(plan):
            applyPositionPlans([plan])
            prepareImmediateReveal(reveal, controller: controller)
            completeImmediateReveal(reveal, controller: controller)
            return true
        case let .asyncFrame(frame):
            return applyHiddenRevealFrame(frame, reveal: reveal, controller: controller)
        }
    }

    private func prepareImmediateReveal(_ reveal: HiddenRevealContext, controller: WMController) {
        let currentTransactions = reveal.revealGroupId.map {
            currentScratchpadRevealTransactionIds(
                in: $0,
                using: controller.workspaceManager
            )
        } ?? []
        controller.withRuntimeFrameJobCancellationSuppressed {
            controller.workspaceManager.setHiddenState(nil, for: reveal.entry.token)
        }
        rebaseScratchpadRevealTransactions(
            currentTransactions,
            to: controller.workspaceManager.worldSeq
        )
        if reveal.hiddenState.isScratchpad {
            controller.requestWorkspaceBarRefresh()
        }
        if reveal.entry.axRef != nil { controller.axManager.unsuppressFrameWrites(reveal.frameEntry) }
    }

    private func completeImmediateReveal(_ reveal: HiddenRevealContext, controller: WMController) {
        if let revealGroupId = reveal.revealGroupId {
            revealGroups.recordSuccess(reveal.entry.token, groupId: revealGroupId)
        } else {
            acceptedPostLayoutAction(
                reveal.onSuccess,
                workspaceIds: [controller.workspaceManager.workspace(for: reveal.entry.token) ?? reveal.entry
                    .workspaceId]
            )?.runIfCurrent(using: controller.workspaceManager)
        }
    }

    private func applyHiddenRevealFrame(
        _ frame: CGRect,
        reveal: HiddenRevealContext,
        controller: WMController
    ) -> Bool {
        guard let axRef = reveal.entry.axRef else {
            guard controller.shellAppWindowManager.setFrame(frame, for: reveal.entry.token),
                  controller.shellAppWindowManager.setHidden(false, for: reveal.entry.token)
            else { return false }
            prepareImmediateReveal(reveal, controller: controller)
            completeImmediateReveal(reveal, controller: controller)
            return true
        }
        if !shouldUsePendingRevealTransaction(for: reveal.entry, hiddenState: reveal.hiddenState) {
            _ = controller.axManager.cancelParkFrameJobs(reveal.frameEntry, reason: "revealed")
            if !controller.workspaceManager.isWindowSuppressedByMacOS(reveal.entry.token) {
                controller.axManager.applyPositionsViaSkyLight(
                    [SkyLightPositionTarget(token: reveal.entry.token, frame: frame)],
                    allowInactive: true
                )
            }
            prepareImmediateReveal(reveal, controller: controller)
            controller.axManager.forceApplyNextFrame(for: reveal.entry.windowId)
            controller.axManager.applyFramesParallel([
                .init(pid: reveal.entry.pid, window: axRef, frame: frame)
            ])
            completeImmediateReveal(reveal, controller: controller)
            return true
        }
        guard let transactionId = beginPendingRevealTransaction(
            for: reveal.entry,
            hiddenState: reveal.hiddenState,
            targetFrame: frame,
            monitor: reveal.monitor,
            onSuccess: reveal.onSuccess,
            revealGroupId: reveal.revealGroupId
        ) else {
            return true
        }
        if reveal.entry.axRef != nil { controller.axManager.unsuppressFrameWrites(reveal.frameEntry) }
        controller.axManager.forceApplyNextFrame(for: reveal.entry.windowId)
        controller.axManager.applyFramesParallel(
            [.init(pid: reveal.entry.pid, window: axRef, frame: frame)],
            terminalObserver: { [weak self] result in
                self?.completePendingRevealTransaction(
                    with: result,
                    transactionId: transactionId
                )
            }
        )
        return true
    }

    private func revealOperation(
        for entry: WindowState,
        monitor: Monitor,
        hiddenState: HiddenState,
        controller: WMController
    ) -> HiddenRevealOperation {
        if hiddenState.workspaceInactive,
           entry.mode == .tiling,
           let settled = settledWorkspaceInactiveFrame(for: entry, monitor: monitor, controller: controller)
        {
            return .asyncFrame(settled)
        }
        return restoreWindowFromHiddenState(entry, monitor: monitor, hiddenState: hiddenState)
    }

    private struct HiddenRevealContext {
        let entry: WindowState
        let monitor: Monitor
        let hiddenState: HiddenState
        let onSuccess: PostLayoutAction?
        let revealGroupId: UInt64?
        let frameEntry: [(pid: pid_t, windowId: Int)]
    }
}
