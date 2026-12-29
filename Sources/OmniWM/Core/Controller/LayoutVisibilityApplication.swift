// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
struct LayoutVisibilityApplication {
    let plan: WorkspaceLayoutPlan
    let monitor: Monitor
    let controller: WMController
    let refreshController: LayoutRefreshController
    let diff: WorkspaceLayoutDiff

    private var resolvedEntries: [WindowToken: WindowState] = [:]
    private var hiddenEntries: [(entry: WindowState, side: HideSide)] = []
    var hiddenTokens: Set<WindowToken> = []
    private var shownEntries: [(entry: WindowState, hiddenState: HiddenState?)] = []
    private var restoreEntries: [(entry: WindowState, hiddenState: HiddenState)] = []
    private var restoreTokens: Set<WindowToken> = []
    private var frameChangeByToken: [WindowToken: CGRect] = [:]
    var pendingRevealTransactionIdsByToken: [WindowToken: UInt64] = [:]
    var blockedRevealTokens: Set<WindowToken> = []

    var deferredVisibleAXTokens: Set<WindowToken> = []
    var frameUpdates: [AXFrameApplicationTarget] = []
    var terminalRecoveryFrameUpdates: [AXFrameApplicationTarget] = []
    var revealFrameUpdates: [(target: AXFrameApplicationTarget, transactionId: UInt64)] = []
    var deferredRevealFrameUpdates: [DeferredRevealFrameUpdate] = []
    struct DeferredRevealFrameUpdate {
        let pid: pid_t
        let windowId: Int
        let frame: CGRect
        let token: WindowToken
    }

    init(
        plan: WorkspaceLayoutPlan,
        monitor: Monitor,
        controller: WMController,
        refreshController: LayoutRefreshController
    ) {
        self.plan = plan
        diff = plan.diff
        self.monitor = monitor
        self.controller = controller
        self.refreshController = refreshController
    }

    mutating func execute() {
        let trackKeepAlive = controller.workspaceManager.hasParkingOcclusionExemptWindows
            || !controller.lastReconciledKeepAlivePlan.placementsByToken.isEmpty
            || !controller.lastKeepAliveClearanceByMonitor.isEmpty
        if trackKeepAlive, plan.isActiveWorkspace {
            controller.seedKeepAliveLayoutClearanceIfNeeded(for: monitor)
        }
        if trackKeepAlive {
            controller.keepAliveReconciliationDeferralDepth += 1
        }
        defer {
            if trackKeepAlive {
                controller.keepAliveReconciliationDeferralDepth = max(
                    0,
                    controller.keepAliveReconciliationDeferralDepth - 1
                )
                refreshController.reconcileKeepAliveState()
            }
        }
        prepareVisibility()
        prepareRestores()
        beginReveals()
        guard let incoming = incomingColumnWindowIds() else {
            applyHiddenEntries()
            applyVisibleEntries()
            return
        }
        refreshController.applyLayoutTransientHides(
            hiddenEntries, monitor: monitor, isAnimationTick: false, preserveWorkspaceInactive: false,
            afterFrameWritesOf: incoming
        ) {
            applyVisibleEntries()
        }
    }

    private mutating func applyVisibleEntries() {
        restoreHiddenEntries()
        clearShownHiddenStates()
        unsuppressVisibleWindows()
        prepareFrames()
        applyFrames()
    }

    private func incomingColumnWindowIds() -> Set<Int>? {
        guard !hiddenEntries.isEmpty, plan.isActiveWorkspace,
              !plan.isAnimationTick, !plan.isSlideInFlight, !plan.isInteractiveResize, !plan.isInteractiveMove,
              diff.parksFullWidthNeighbors || !restoreEntries.isEmpty || !controller.axManager.deferredParkRequests
                  .isEmpty,
              controller.isNiriStrip(plan.workspaceId) else { return nil }
        var incoming = controller.axManager.deferredParkDependencies(for: hiddenTokens)
        if diff.parksFullWidthNeighbors {
            for (token, frame) in frameChangeByToken
                where !hiddenTokens.contains(token) && frame.intersects(plan.monitor.workingFrame)
            {
                incoming.insert(token.windowId)
            }
        }
        for (entry, hidden) in restoreEntries
            where hidden.offscreenSide != nil && entry.axRef != nil && frameChangeByToken[entry.token] != nil
        {
            incoming.insert(entry.windowId)
        }
        return incoming.isEmpty ? nil : incoming
    }

    private func applyHiddenEntries() {
        guard plan.isAnimationTick, plan.monitor.orientation == .vertical || diff.showsSharedEdgePreviews else {
            refreshController.applyLayoutTransientHides(
                hiddenEntries, monitor: monitor, isAnimationTick: plan.isAnimationTick,
                preserveWorkspaceInactive: !plan.isActiveWorkspace,
                trustsKnownFrames: plan.isSlideInFlight
            )
            return
        }
        var nativeParkEntries: [(entry: WindowState, side: HideSide)] = []
        var deferredParkEntries: [(entry: WindowState, side: HideSide)] = []
        for hidden in hiddenEntries {
            if diff.showsSharedEdgePreviews || hidden.side == AxisHideEdge.minimum.encodedHideSide,
               diff.edgeHiddenFrames[hidden.entry.token] != nil
               || controller.axManager.pendingParkFrameRequest(for: hidden.entry.windowId)?.pid == hidden.entry.pid
            {
                nativeParkEntries.append(hidden)
            } else {
                deferredParkEntries.append(hidden)
            }
        }
        refreshController.applyLayoutTransientHides(
            deferredParkEntries, monitor: monitor, isAnimationTick: true,
            preserveWorkspaceInactive: !plan.isActiveWorkspace
        )
        refreshController.applyLayoutTransientHides(
            nativeParkEntries, monitor: monitor, isAnimationTick: true,
            preserveWorkspaceInactive: !plan.isActiveWorkspace, requiresNativePark: true
        )
    }

    private mutating func prepareVisibility() {
        for change in diff.frameChanges {
            frameChangeByToken[change.token] = change.applicationFrame
        }

        for change in diff.visibilityChanges {
            switch change {
            case let .show(token):
                guard let entry = resolveEntry(for: token) else { continue }
                guard entry.layoutReason != .nativeFullscreen else { continue }
                shownEntries.append((entry, controller.workspaceManager.hiddenState(for: token)))
            case let .hide(token, side):
                hiddenTokens.insert(token)
                guard let entry = resolveEntry(for: token) else { continue }
                guard entry.layoutReason != .nativeFullscreen else { continue }
                hiddenEntries.append((entry, side))
            }
        }

        for change in diff.deferredHides {
            hiddenTokens.insert(change.token)
        }
    }

    private mutating func prepareRestores() {
        for restoreChange in diff.restoreChanges where !hiddenTokens.contains(restoreChange.token) {
            guard restoreTokens.insert(restoreChange.token).inserted,
                  let entry = resolveEntry(for: restoreChange.token)
            else {
                continue
            }
            guard entry.layoutReason != .nativeFullscreen else { continue }
            restoreEntries.append((entry, restoreChange.hiddenState))
        }

        for (entry, hiddenState) in shownEntries
            where !hiddenTokens.contains(entry.token) && !isDeferredReveal(entry.token)
        {
            guard let hiddenState, restoreTokens.insert(entry.token).inserted else { continue }
            restoreEntries.append((entry, hiddenState))
        }
    }

    private mutating func beginReveals() {
        for (entry, hiddenState) in restoreEntries {
            beginReveal(entry, hiddenState: hiddenState)
        }
        for (entry, hiddenState) in shownEntries where !restoreTokens.contains(entry.token) {
            guard let hiddenState else { continue }
            beginReveal(entry, hiddenState: hiddenState)
        }
    }

    private mutating func beginReveal(_ entry: WindowState, hiddenState: HiddenState) {
        guard refreshController.shouldUsePendingRevealTransaction(
            for: entry,
            hiddenState: hiddenState
        ) else {
            return
        }
        if let targetFrame = frameChangeByToken[entry.token] {
            if let transactionId = refreshController.beginPendingRevealTransaction(
                for: entry,
                hiddenState: hiddenState,
                targetFrame: targetFrame,
                monitor: monitor
            ) {
                pendingRevealTransactionIdsByToken[entry.token] = transactionId
            } else {
                blockedRevealTokens.insert(entry.token)
            }
        } else if refreshController.hasPendingRevealTransaction(for: entry.windowId) {
            blockedRevealTokens.insert(entry.token)
        }
    }

    private mutating func restoreHiddenEntries() {
        if !restoreEntries.isEmpty {
            var frameBackedLayoutTransientTokens: Set<WindowToken> = []
            frameBackedLayoutTransientTokens.reserveCapacity(restoreEntries.count)
            let restorePlans: [LayoutRefreshController.WindowPositionPlan] = restoreEntries
                .compactMap { entry, hiddenState in
                    guard !blockedRevealTokens.contains(entry.token),
                          pendingRevealTransactionIdsByToken[entry.token] == nil
                    else { return nil }
                    if let plannedFrame = LayoutDiffExecutor.frameBackedLayoutTransientRestoreFrame(
                        hiddenState: hiddenState,
                        frameChange: frameChangeByToken[entry.token]
                    ) {
                        frameBackedLayoutTransientTokens.insert(entry.token)
                        return LayoutRefreshController.WindowPositionPlan(
                            entry: entry,
                            frame: plannedFrame,
                            forcesVisibleAXWrite: hiddenState.workspaceInactive
                        )
                    }
                    return refreshController.makeRestorePositionPlan(
                        for: entry,
                        monitor: monitor,
                        hiddenState: hiddenState
                    )
                }
            deferredVisibleAXTokens = refreshController.applyPositionPlans(
                restorePlans,
                deferringVisibleAXFor: frameBackedLayoutTransientTokens
            )

            for (entry, _) in restoreEntries
                where pendingRevealTransactionIdsByToken[entry.token] == nil
                && !blockedRevealTokens.contains(entry.token)
            {
                controller.workspaceManager.setHiddenState(nil, for: entry.token)
            }
        }
    }

    private func clearShownHiddenStates() {
        if !shownEntries.isEmpty {
            for (entry, _) in shownEntries
                where !restoreTokens.contains(entry.token)
                && pendingRevealTransactionIdsByToken[entry.token] == nil
                && !blockedRevealTokens.contains(entry.token)
                && !isDeferredReveal(entry.token)
            {
                controller.workspaceManager.setHiddenState(nil, for: entry.token)
            }
        }
    }

    private func unsuppressVisibleWindows() {
        if !restoreEntries.isEmpty || !shownEntries.isEmpty {
            var visibleJobs: [(pid: pid_t, windowId: Int)] = []
            visibleJobs.reserveCapacity(restoreEntries.count + shownEntries.count)
            var seenTokens: Set<WindowToken> = []

            for (entry, _) in restoreEntries
                where !blockedRevealTokens.contains(entry.token)
                && seenTokens.insert(entry.token).inserted
            {
                if entry.axRef != nil { visibleJobs.append((entry.pid, entry.windowId)) }
            }

            for (entry, _) in shownEntries
                where !blockedRevealTokens.contains(entry.token)
                && seenTokens.insert(entry.token).inserted
            {
                if entry.axRef != nil { visibleJobs.append((entry.pid, entry.windowId)) }
            }

            if !visibleJobs.isEmpty {
                controller.axManager.unsuppressFrameWrites(visibleJobs)
            }
        }
    }

    mutating func resolveEntry(for token: WindowToken) -> WindowState? {
        if let cached = resolvedEntries[token] {
            return cached
        }
        guard let entry = controller.workspaceManager.entry(for: token) else {
            return nil
        }
        resolvedEntries[token] = entry
        return entry
    }

    func isDeferredReveal(_ token: WindowToken) -> Bool {
        diff.deferredHides.contains { $0.revealToken == token }
    }
}
