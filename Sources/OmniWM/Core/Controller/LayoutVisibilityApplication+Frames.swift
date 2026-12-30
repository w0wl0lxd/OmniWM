// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension LayoutVisibilityApplication {
    @inline(__always)
    mutating func prepareFrames() {
        frameUpdates.reserveCapacity(diff.frameChanges.count)
        revealFrameUpdates.reserveCapacity(pendingRevealTransactionIdsByToken.count)
        deferredRevealFrameUpdates.reserveCapacity(diff.deferredHides.count)

        for change in diff.frameChanges {
            guard !hiddenTokens.contains(change.token),
                  let entry = resolveEntry(for: change.token),
                  !blockedRevealTokens.contains(change.token)
            else {
                continue
            }
            guard entry.layoutReason != .nativeFullscreen else { continue }
            guard let axRef = entry.axRef else {
                applyHostedFrame(change, entry: entry)
                continue
            }
            if deferredVisibleAXTokens.contains(change.token) {
                controller.axManager.markWindowActive(entry.windowId)
                controller.axManager.forceApplyNextFrame(for: entry.windowId)
            }
            if pendingRevealTransactionIdsByToken[change.token] != nil {
                controller.axManager.forceApplyNextFrame(for: entry.windowId)
            }
            if let transactionId = pendingRevealTransactionIdsByToken[change.token] {
                revealFrameUpdates.append((
                    target: AXFrameApplicationTarget(
                        pid: entry.pid, window: axRef, frame: change.applicationFrame,
                        widthPresetGeneration: change.widthPresetGeneration
                    ),
                    transactionId: transactionId
                ))
            } else {
                if isDeferredReveal(change.token) {
                    controller.axManager.forceApplyNextFrame(for: entry.windowId)
                    deferredRevealFrameUpdates.append(
                        DeferredRevealFrameUpdate(
                            pid: entry.pid,
                            windowId: entry.windowId,
                            frame: change.applicationFrame,
                            token: change.token
                        )
                    )
                    continue
                }
                prepareOrdinaryFrame(change, entry: entry, axRef: axRef)
            }
        }
    }

    @inline(__always)
    private func applyHostedFrame(_ change: LayoutFrameChange, entry: borrowing WindowState) {
        let token = entry.token
        guard controller.shellAppWindowManager.setFrame(
            change.applicationFrame,
            for: token,
            components: change.components
        )
        else { return }
        controller.shellAppWindowManager.setHidden(false, for: token)
        guard isDeferredReveal(token) else { return }
        let hides = diff.deferredHides.filter { $0.revealToken == token }.compactMap { hide in
            controller.workspaceManager.entry(for: hide.token).map { ($0, hide.side) }
        }
        refreshController.applyLayoutTransientHides(
            hides, monitor: monitor, isAnimationTick: plan.isAnimationTick,
            preserveWorkspaceInactive: !plan.isActiveWorkspace
        )
    }

    @inline(__always)
    private mutating func prepareOrdinaryFrame(
        _ change: LayoutFrameChange,
        entry: borrowing WindowState,
        axRef: AXWindowRef
    ) {
        let forceNativeFullscreenRestoreApply = refreshController
            .consumeNativeFullscreenRestoredFrameApply(for: change.token)
        if change.forceApply || forceNativeFullscreenRestoreApply {
            controller.axManager.forceApplyNextFrame(for: entry.windowId)
        }
        let frameUpdate = AXFrameApplicationTarget(
            pid: entry.pid,
            window: axRef,
            frame: change.applicationFrame,
            components: revealComponents(for: change, entry: entry, axRef: axRef),
            restoresNativeFullscreen: forceNativeFullscreenRestoreApply,
            allowsPostConfirmationReversion: change.allowsPostConfirmationReversion,
            widthPresetGeneration: change.widthPresetGeneration
        )
        if change.allowsTerminalRecovery {
            terminalRecoveryFrameUpdates.append(frameUpdate)
        } else {
            frameUpdates.append(frameUpdate)
        }
    }

    @inline(__always)
    private func revealComponents(
        for change: LayoutFrameChange,
        entry: borrowing WindowState,
        axRef: AXWindowRef
    ) -> FrameMutationComponents {
        guard deferredVisibleAXTokens.contains(change.token) else { return change.components }
        return Self.revealComponents(
            requested: change.components,
            targetSize: change.applicationFrame.size,
            currentSize: refreshController.fastFrame(for: entry.token, axRef: axRef)?.size
        )
    }

    static func revealComponents(
        requested: FrameMutationComponents,
        targetSize: CGSize,
        currentSize: CGSize?
    ) -> FrameMutationComponents {
        guard requested == .all,
              let currentSize,
              currentSize.isWithinFrameTolerance(of: targetSize)
        else { return requested }
        return .position
    }

    @inline(__always)
    func applyFrames() {
        LayoutDiffExecutor.applyFrameUpdates(
            frameUpdates,
            isAnimationTick: plan.isAnimationTick,
            isInteractiveResize: plan.isInteractiveResize,
            displayId: monitor.displayId,
            workspaceId: plan.workspaceId,
            refreshController: refreshController,
            controller: controller
        )
        refreshController.applyWorkspaceMonitorRelocationFrameUpdates(
            terminalRecoveryFrameUpdates,
            workspaceId: plan.workspaceId,
            monitorId: monitor.id,
            controller: controller
        )

        applyDeferredRevealFrames()
        applyRevealFrames()
    }

    private func applyRevealFrames() {
        if !revealFrameUpdates.isEmpty {
            var revealTransactionIdsByWindowId: [Int: UInt64] = [:]
            revealTransactionIdsByWindowId.reserveCapacity(revealFrameUpdates.count)
            for update in revealFrameUpdates {
                refreshController.refreshPendingRevealTransactionPlannedSeq(
                    forWindowId: update.target.windowId,
                    transactionId: update.transactionId
                )
                revealTransactionIdsByWindowId[update.target.windowId] = update.transactionId
            }
            controller.axManager.applyFramesParallel(
                revealFrameUpdates.map(\.target),
                terminalObserver: { [weak refreshController, revealTransactionIdsByWindowId] result in
                    guard let refreshController,
                          let transactionId = revealTransactionIdsByWindowId[result.windowId]
                          ?? refreshController.pendingRevealTransactionId(forWindowId: result.windowId)
                    else {
                        return
                    }
                    refreshController.completePendingRevealTransaction(
                        with: result,
                        transactionId: transactionId
                    )
                },
                animationDisplay: plan.isInteractiveResize ? nil : refreshController.frameAnimationDisplay(
                    on: monitor.displayId, in: plan.workspaceId, isAnimationTick: plan.isAnimationTick
                )
            )
        }
    }

    private func applyDeferredRevealFrames() {
        guard !deferredRevealFrameUpdates.isEmpty else { return }
        for update in deferredRevealFrameUpdates {
            guard let entry = controller.workspaceManager.entry(for: update.token),
                  let axRef = entry.axRef,
                  let transactionId = refreshController.dwindleHandler.groupReveals.beginPendingGroupRevealTransaction(
                      for: entry,
                      targetFrame: update.frame,
                      monitor: monitor,
                      hides: diff.deferredHides.filter { $0.revealToken == update.token },
                      preserveWorkspaceInactive: !plan.isActiveWorkspace
                  )
            else {
                continue
            }
            controller.axManager.applyFramesParallel(
                [.init(pid: entry.pid, window: axRef, frame: update.frame)],
                terminalObserver: { [weak refreshController] result in
                    refreshController?.dwindleHandler.groupReveals.completePendingGroupRevealTransaction(
                        with: result,
                        transactionId: transactionId
                    )
                }
            )
        }
    }
}
