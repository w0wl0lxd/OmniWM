// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

@MainActor final class LayoutRefreshController: NSObject {
    typealias PostLayoutAction = @MainActor () -> Void

    weak var controller: WMController?
    static let hiddenWindowEdgeRevealEpsilon: CGFloat = 1.0
    static let delayedRevealVerificationDelay: Duration = .milliseconds(50)

    enum HideReason {
        case workspaceInactive
        case layoutTransient
        case scratchpad
    }

    enum HiddenRevealTerminalOutcome {
        case success
        case delayedVerification
        case failure
    }

    struct ScratchpadRevealOutcome {
        let revealedHandles: [WindowHandle]
    }

    struct PendingRevealTransaction {
        let id: UInt64
        var token: WindowToken
        var pid: pid_t
        var windowId: Int
        var workspaceId: WorkspaceDescriptor.ID
        var plannedSeq: UInt64
        let targetFrame: CGRect
        let targetMonitorId: Monitor.ID
        let hiddenState: HiddenState
        var postSuccessActions: [RefreshPostLayoutAction]
        var delayedVerificationScheduled: Bool = false
        var revealGroupId: UInt64?
    }

    var layoutState = LayoutRefreshState()
    var parkingObstacles: [ExternalDisplayBounds] = []
    var carriedWindowDrawStamp: CarriedWindowDrawStamp?
    private var layoutBuildMetrics = LayoutBuildMetrics()
    var displayTickMetrics = DisplayTickMetrics()
    var performanceCounters: PerformanceCounters?
    var displayLinkActivationForTests: ((CGDirectDisplayID) -> Bool)?
    var screenParametersHandledForTests: (() -> Void)?
    var displayLinkCreationAllowedForTests: ((CGDirectDisplayID) -> Bool)?
    var activeDisplayLinkCountForTests: (() -> Int)?
    var fullRescanEnumerationSnapshotForTests: AXManager.FullRescanEnumerationSnapshot?
    private var activeFrameContext: LayoutRefreshFrameContext?
    var nextPendingRevealTransactionId: UInt64 = 1
    var pendingRevealTransactionsByWindowId: [Int: PendingRevealTransaction] = [:]
    var pendingRevealVerificationTasksByWindowId: [Int: Task<Void, Never>] = [:]
    private(set) lazy var revealGroups = ScratchpadRevealGroups(controller: controller)
    var nativeFullscreenRestoredFrameApplyTokens: Set<WindowToken> = []
    var steamBootstrapForPID = SteamUpdaterWindow.bootstrap(for:)
    var steamUpdaterWindow: SteamUpdaterWindow?
    var pendingSteamUpdaterRestoration: (updater: SteamUpdaterWindow, task: Task<Void, Never>?)?

    var fastFrameProvider: (WindowToken, AXWindowRef) -> CGRect? = { _, axRef in
        AXWindowService.framePreferFast(axRef)
    }

    var nativeSpaceWindowInventoryProvider: (Set<UInt64>) -> NativeSpaceWindowInventoryResult = {
        SkyLight.shared.nativeSpaceWindowInventory(spaceIds: $0)
    }

    var windowBoundsProvider: ([UInt32]) -> [UInt32: CGRect] = { SkyLight.shared.getWindowBounds($0) }
    var parkFrameRegistrationsAvailableForTesting: Bool?

    var hasActiveFrameContext: Bool {
        activeFrameContext != nil
    }

    func primeFrames(for targets: borrowing [HideTarget], skipping isKnown: (HideTarget) -> Bool) {
        activeFrameContext?.prime(copy targets, skipping: isKnown, using: windowBoundsProvider)
    }

    @inline(__always)
    func terminalHideBounds(
        for targets: borrowing [HideTarget],
        eligible: Bool
    ) -> [UInt32: CGRect]? {
        guard eligible, targets.count > 1, activeFrameContext == nil, SkyLight.shared.isTransactionScopeActive else {
            return nil
        }
        return collectTerminalHideBounds(for: targets)
    }

    @inline(never)
    private func collectTerminalHideBounds(for targets: borrowing [HideTarget]) -> [UInt32: CGRect]? {
        var ids: [UInt32] = []
        ids.reserveCapacity(targets.count)
        for index in targets.indices where targets[index].entry.axRef != nil {
            if let windowId = UInt32(exactly: targets[index].entry.windowId) {
                ids.append(windowId)
            }
        }
        guard ids.count > 1 else { return nil }
        return windowBoundsProvider(ids)
    }

    @inline(never)
    func withTerminalHideBounds(
        for targets: borrowing [HideTarget],
        eligible: Bool,
        _ apply: ([UInt32: CGRect]?) -> Void
    ) {
        apply(terminalHideBounds(for: targets, eligible: eligible))
    }

    func fastFrame(for token: WindowToken, axRef: AXWindowRef?) -> CGRect? {
        guard let axRef else { return controller?.shellAppWindowManager.frame(for: token) }
        return activeFrameContext?.fastFrame(for: token, axRef: axRef)
            ?? fastFrameProvider(token, axRef)
    }

    private(set) lazy var niriHandler = NiriLayoutHandler(controller: controller)
    lazy var workspaceSwipe = WorkspaceSwipePresentation(refreshController: self)
    private(set) lazy var dwindleHandler = DwindleLayoutHandler(controller: controller)
    private(set) lazy var diffExecutor = LayoutDiffExecutor(refreshController: self)

    var isDiscoveryInProgress: Bool {
        layoutState.activeFullEnumerationCount > 0
    }

    init(controller: WMController) {
        self.controller = controller
        super.init()
    }

    func executeEffectPlan(_ plan: EffectPlan, generation: UInt64) -> Bool {
        guard let controller else { return false }
        guard isCurrentRefreshGeneration(generation) else { return false }

        activeFrameContext = LayoutRefreshFrameContext()
        defer { activeFrameContext = nil }

        applyEffectPlan(plan, controller: controller)

        return true
    }

    func resetState() {
        retireSteamUpdaterWindow()
        workspaceSwipe.cancelAll(reason: "reset")
        workspaceSwipe.cancelDeferredWarms()
        let discardedScratchpadIndices = revealGroups.indices()
        layoutState.activeRefreshTask?.cancel()
        layoutState.activeRefreshTask = nil
        layoutState.pendingDebounceTask?.cancel()
        layoutState.pendingDebounceTask = nil
        layoutState.missingConfirmationTask?.cancel()
        layoutState.missingConfirmationTask = nil
        layoutState.pendingMissingConfirmationScope = nil
        layoutState.consecutiveMissCountByHandle.removeAll(keepingCapacity: true)
        layoutState.inventoryStabilityBarrierActive = false
        layoutState.inventoryStabilityHoldFullRescans = false
        layoutState.inventoryStabilityHeldFullRescan = nil
        layoutState.trailingAuditTask?.cancel()
        layoutState.trailingAuditTask = nil
        layoutState.activeRefresh = nil
        layoutState.pendingRefresh = nil
        layoutState.isRefreshSuspendedForLockScreen = false
        layoutState.isAwaitingPostUnlockTopologySample = false
        layoutState.didExecuteEffectPlan = false
        layoutState.refreshGeneration &+= 1
        for (_, task) in pendingRevealVerificationTasksByWindowId {
            task.cancel()
        }
        pendingRevealVerificationTasksByWindowId.removeAll()
        pendingRevealTransactionsByWindowId.removeAll()
        revealGroups.discardAll()
        for index in discardedScratchpadIndices {
            reconcileRevealedScratchpadAfterGroupDiscard(index)
        }
        nextPendingRevealTransactionId = 1
        revealGroups.resetIdentitySequence()
        dwindleHandler.groupReveals.resetPendingGroupReveals()
        nativeFullscreenRestoredFrameApplyTokens.removeAll()

        resetDisplayLinkAndAnimationState()

        controller?.axManager.clearInactiveWorkspaceWindows()
        layoutState.lastHidePassActiveWorkspaceIds = nil
        layoutState.backingScaleByDisplay = nil

        if let observer = layoutState.screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            layoutState.screenChangeObserver = nil
        }
        layoutState.wallpaperStoreObservation?.cancel()
        layoutState.wallpaperStoreObservation = nil
    }

    func displayTickMetricsSnapshot() -> DisplayTickMetrics {
        displayTickMetrics
    }

    func layoutBuildMetricsCounts() -> LayoutBuildMetrics.Counts {
        layoutBuildMetrics.counts
    }

    func layoutBuildMetricsDump() -> String {
        layoutBuildMetrics.dump()
    }

    func recordScrollBuild(seconds: Double, workspaceCount: Int, windowCount: Int) {
        recordLayoutBuild(
            seconds: seconds,
            route: .scrollTick,
            workspaceCount: workspaceCount,
            windowCount: windowCount
        )
    }
}

extension LayoutRefreshController {
    func recordLayoutBuild(seconds: Double, route: LayoutBuildMetrics.Route, workspaceCount: Int, windowCount: Int) {
        layoutBuildMetrics.recordBuild(
            seconds: seconds,
            route: route,
            workspaceCount: workspaceCount,
            windowCount: windowCount
        )
    }

    func recordCompletedLayoutCycle() {
        layoutBuildMetrics.recordCompletedCycle()
    }

    var isRefreshQueued: Bool {
        layoutState.activeRefresh != nil || layoutState.pendingRefresh != nil || layoutState.pendingDebounceTask != nil
    }
}

extension LayoutRefreshController {
    func applyLayoutMutations(_ plan: WorkspaceLayoutPlan, controller: WMController) {
        controller.withRuntimeFrameJobCancellationSuppressed {
            if plan.sessionPatch.viewportState != nil || plan.sessionPatch.rememberedFocusToken != nil {
                controller.workspaceManager.applySessionPatch(plan.sessionPatch)
            }
            diffExecutor.execute(plan, controller: controller)
            if !plan.isAnimationTick {
                controller.shellAppWindowManager.reconcileAttachedGeometry(in: plan.workspaceId)
            }
            controller.workspaceManager.setNiriRestorePlacements(plan.niriRestorePlacements)
            controller.workspaceManager.setDwindleRestorePlacements(plan.dwindleRestorePlacements)
        }
    }
}
