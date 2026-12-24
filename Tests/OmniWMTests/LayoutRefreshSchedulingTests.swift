// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class LayoutRefreshSchedulingTests: XCTestCase {
    func testAllRefreshKindsRemainMergedAcrossActorDrainsAndExecuteOnceAfterUnlock() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        defer {
            refreshController.resetState()
            controller.isLockScreenActive = false
        }
        let workspaceId = WorkspaceDescriptor.ID()
        let refreshes = [
            LayoutRefreshController.ScheduledRefresh(
                kind: .fullRescan,
                reason: .startup
            ),
            LayoutRefreshController.ScheduledRefresh(
                kind: .relayout,
                reason: .layoutConfigChanged,
                affectedWorkspaceIds: [workspaceId]
            ),
            LayoutRefreshController.ScheduledRefresh(
                kind: .immediateRelayout,
                reason: .layoutCommand,
                affectedWorkspaceIds: [workspaceId]
            ),
            LayoutRefreshController.ScheduledRefresh(
                kind: .visibilityRefresh,
                reason: .appHidden,
                affectedWorkspaceIds: [workspaceId]
            ),
            LayoutRefreshController.ScheduledRefresh(
                kind: .windowRemoval,
                reason: .windowDestroyed,
                affectedWorkspaceIds: [workspaceId]
            )
        ]

        refreshController.beginPerformanceCapture()
        controller.isLockScreenActive = true
        for refresh in refreshes {
            refreshController.enqueueRefresh(refresh)
        }

        XCTAssertNil(refreshController.layoutState.activeRefresh)
        XCTAssertNil(refreshController.layoutState.activeRefreshTask)
        XCTAssertEqual(refreshController.layoutState.pendingRefresh?.kind, .fullRescan)
        let lockedMetrics = try XCTUnwrap(refreshController.performanceSnapshot())
        XCTAssertEqual(lockedMetrics.refreshesEnqueued, 5)
        XCTAssertEqual(lockedMetrics.refreshesMerged, 4)
        XCTAssertEqual(lockedMetrics.refreshesStarted, 0)
        XCTAssertEqual(lockedMetrics.lockedRefreshDeferrals, 5)

        controller.isLockScreenActive = false
        XCTAssertTrue(refreshController.layoutState.isRefreshSuspendedForLockScreen)
        XCTAssertTrue(refreshController.layoutState.isAwaitingPostUnlockTopologySample)
        XCTAssertEqual(refreshController.performanceSnapshot()?.refreshesStarted, 0)

        refreshController.resumeAfterPostUnlockTopologySample()
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        let unlockedMetrics = try XCTUnwrap(refreshController.endPerformanceCapture())
        XCTAssertEqual(unlockedMetrics.refreshesStarted, 1)
        XCTAssertEqual(unlockedMetrics.refreshesCompleted, 1)
        XCTAssertEqual(unlockedMetrics.refreshesIncomplete, 0)
        XCTAssertNil(refreshController.layoutState.activeRefresh)
        XCTAssertNil(refreshController.layoutState.pendingRefresh)
    }

    func testImmediateRelayoutAbsorbsRelayoutIntoOneCycleInBothMergeOrders() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        defer {
            refreshController.resetState()
            controller.isLockScreenActive = false
        }
        let relayoutWorkspaceId = WorkspaceDescriptor.ID()
        let commandWorkspaceId = WorkspaceDescriptor.ID()
        let relayout = LayoutRefreshController.ScheduledRefresh(
            kind: .relayout,
            reason: .workspaceConfigChanged,
            affectedWorkspaceIds: [relayoutWorkspaceId]
        )
        let command = LayoutRefreshController.ScheduledRefresh(
            kind: .immediateRelayout,
            reason: .layoutCommand,
            affectedWorkspaceIds: [commandWorkspaceId]
        )

        for refreshes in [[relayout, command], [command, relayout]] {
            refreshController.beginPerformanceCapture()
            controller.isLockScreenActive = true
            for refresh in refreshes {
                refreshController.enqueueRefresh(refresh)
            }

            let pending = try XCTUnwrap(refreshController.layoutState.pendingRefresh)
            XCTAssertEqual(pending.kind, .immediateRelayout)
            XCTAssertEqual(pending.reason, .layoutCommand)
            XCTAssertTrue(pending.absorbsRelayout)
            XCTAssertTrue(pending.reconcilesWorkspaceMonitorState)
            XCTAssertEqual(pending.affectedWorkspaceIds, [relayoutWorkspaceId, commandWorkspaceId])
            XCTAssertNil(pending.followUpRefresh)

            controller.isLockScreenActive = false
            refreshController.resumeAfterPostUnlockTopologySample()
            await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

            let metrics = try XCTUnwrap(refreshController.endPerformanceCapture())
            XCTAssertEqual(metrics.refreshesStarted, 1)
            XCTAssertEqual(metrics.refreshesCompleted, 1)
        }
    }

    func testAbsorbedRelayoutSurvivesWindowRemovalAndCancellation() throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        let workspaceId = WorkspaceDescriptor.ID()
        defer { refreshController.resetState() }
        var absorbing = LayoutRefreshController.ScheduledRefresh(
            kind: .immediateRelayout,
            reason: .layoutCommand,
            affectedWorkspaceIds: [workspaceId]
        )
        absorbing.absorbsRelayout = true
        let removal = LayoutRefreshController.ScheduledRefresh(
            kind: .windowRemoval,
            reason: .windowDestroyed,
            affectedWorkspaceIds: [workspaceId]
        )

        for refreshes in [[absorbing, removal], [removal, absorbing]] {
            refreshController.layoutState.pendingRefresh = nil
            for refresh in refreshes {
                refreshController.mergePendingRefresh(refresh)
            }
            let pending = try XCTUnwrap(refreshController.layoutState.pendingRefresh)
            XCTAssertEqual(pending.kind, .windowRemoval)
            XCTAssertEqual(pending.followUpRefresh?.kind, .immediateRelayout)
            XCTAssertEqual(pending.followUpRefresh?.absorbsRelayout, true)
        }

        refreshController.layoutState.pendingRefresh = removal
        refreshController.preserveCancelledRefreshState(absorbing)
        XCTAssertEqual(refreshController.layoutState.pendingRefresh?.followUpRefresh?.absorbsRelayout, true)

        refreshController.layoutState.pendingRefresh = .init(
            kind: .immediateRelayout,
            reason: .layoutCommand,
            affectedWorkspaceIds: [workspaceId]
        )
        refreshController.preserveCancelledRefreshState(.init(
            kind: .relayout,
            reason: .layoutConfigChanged,
            affectedWorkspaceIds: [workspaceId]
        ))
        let preserved = try XCTUnwrap(refreshController.layoutState.pendingRefresh)
        XCTAssertEqual(preserved.kind, .immediateRelayout)
        XCTAssertTrue(preserved.absorbsRelayout)
        XCTAssertNil(preserved.followUpRefresh)
    }

    func testCommandAbsorbsTheSupersededRefreshBeforeItBuilds() async throws {
        let superseded: [(kind: LayoutRefreshController.ScheduledRefreshKind, reason: RefreshReason)] = [
            (.relayout, .layoutConfigChanged),
            (.visibilityRefresh, .appHidden)
        ]
        for older in superseded {
            let controller = WindowAdmissionTestSupport.controller()
            let refreshController = controller.layoutRefreshController
            defer { refreshController.resetState() }
            let olderWorkspaceId = WorkspaceDescriptor.ID()
            let commandWorkspaceId = WorkspaceDescriptor.ID()
            var executions: [(action: String, kind: LayoutRefreshController.ScheduledRefreshKind?)] = []
            let builds = refreshController.layoutBuildMetricsCounts()
            refreshController.beginPerformanceCapture()

            refreshController.enqueueRefresh(.init(
                kind: older.kind,
                reason: older.reason,
                affectedWorkspaceIds: [olderWorkspaceId],
                postLayout: RefreshPostLayoutAction(action: {
                    executions.append(("older", refreshController.layoutState.activeRefresh?.kind))
                    let active = refreshController.layoutState.activeRefresh
                    XCTAssertEqual(active?.affectedWorkspaceIds, [olderWorkspaceId, commandWorkspaceId])
                    XCTAssertEqual(active?.absorbsRelayout, true)
                    XCTAssertNil(active?.followUpRefresh)
                })
            ))
            refreshController.enqueueRefresh(.init(
                kind: .immediateRelayout,
                reason: .layoutCommand,
                affectedWorkspaceIds: [commandWorkspaceId],
                postLayout: RefreshPostLayoutAction(action: {
                    executions.append(("command", refreshController.layoutState.activeRefresh?.kind))
                })
            ))
            await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

            XCTAssertEqual(executions.map { $0.action }, ["older", "command"])
            XCTAssertEqual(executions.map { $0.kind }, [.immediateRelayout, .immediateRelayout])
            XCTAssertEqual(refreshController.layoutBuildMetricsCounts().totalBuilds, builds.totalBuilds + 1)
            let metrics = try XCTUnwrap(refreshController.endPerformanceCapture())
            XCTAssertEqual(metrics.refreshesStarted, 2)
            XCTAssertEqual(metrics.refreshesCompleted, 1)
            XCTAssertEqual(metrics.refreshesAbsorbed, 1)
            XCTAssertEqual(metrics.refreshesIncomplete, 0)
            XCTAssertEqual(metrics.maximumConsecutiveRequeues, 0)
        }
    }

    func testEveryLayoutRefreshRecordsOneRelayoutBuildPerCycle() async {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        defer { refreshController.resetState() }
        let refreshes: [LayoutRefreshController.ScheduledRefresh] = [
            .init(kind: .relayout, reason: .layoutConfigChanged, affectedWorkspaceIds: [WorkspaceDescriptor.ID()]),
            .init(kind: .immediateRelayout, reason: .layoutCommand, affectedWorkspaceIds: [WorkspaceDescriptor.ID()]),
            .init(kind: .visibilityRefresh, reason: .appHidden, affectedWorkspaceIds: [WorkspaceDescriptor.ID()]),
            .init(kind: .windowRemoval, reason: .windowDestroyed)
        ]
        for refresh in refreshes {
            var expected = refreshController.layoutBuildMetricsCounts()
            expected.relayoutBuilds += 1
            expected.completedRelayoutCycles += 1

            refreshController.enqueueRefresh(refresh)
            await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

            XCTAssertEqual(refreshController.layoutBuildMetricsCounts(), expected, "\(refresh.kind)")
        }
    }

    func testSupersededRelayoutStillRunsBeforeAPendingRescan() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        defer { refreshController.resetState() }
        var executedKinds: [LayoutRefreshController.ScheduledRefreshKind?] = []

        refreshController.enqueueRefresh(.init(
            kind: .immediateRelayout,
            reason: .layoutCommand,
            affectedWorkspaceIds: [WorkspaceDescriptor.ID()],
            postLayout: RefreshPostLayoutAction(action: {
                executedKinds.append(refreshController.layoutState.activeRefresh?.kind)
            })
        ))
        refreshController.enqueueRefresh(.init(
            kind: .fullRescan,
            reason: .appLaunched,
            rescanScope: .targeted(appPIDs: [902], nativeSpaceIds: [])
        ))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        XCTAssertEqual(executedKinds, [.immediateRelayout])
    }

    func testLockSuspendsAndMergesRefreshesUntilUnlock() throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        let firstWorkspaceId = WorkspaceDescriptor.ID()
        let secondWorkspaceId = WorkspaceDescriptor.ID()
        defer {
            refreshController.resetState()
            controller.isLockScreenActive = false
        }

        refreshController.beginPerformanceCapture()
        controller.isLockScreenActive = true
        refreshController.requestImmediateRelayout(
            reason: .layoutCommand,
            affectedWorkspaceIds: [firstWorkspaceId]
        )
        refreshController.requestImmediateRelayout(
            reason: .interactiveGesture,
            affectedWorkspaceIds: [secondWorkspaceId]
        )

        XCTAssertTrue(refreshController.layoutState.isRefreshSuspendedForLockScreen)
        XCTAssertNil(refreshController.layoutState.activeRefresh)
        XCTAssertNil(refreshController.layoutState.activeRefreshTask)
        let pending = try XCTUnwrap(refreshController.layoutState.pendingRefresh)
        XCTAssertEqual(pending.kind, .immediateRelayout)
        XCTAssertEqual(pending.reason, .interactiveGesture)
        XCTAssertEqual(
            pending.affectedWorkspaceIds,
            [firstWorkspaceId, secondWorkspaceId]
        )

        controller.isLockScreenActive = false

        XCTAssertTrue(refreshController.layoutState.isRefreshSuspendedForLockScreen)
        XCTAssertTrue(refreshController.layoutState.isAwaitingPostUnlockTopologySample)
        XCTAssertNil(refreshController.layoutState.activeRefresh)
        XCTAssertEqual(refreshController.performanceSnapshot()?.refreshesStarted, 0)

        refreshController.resumeAfterPostUnlockTopologySample()

        XCTAssertFalse(refreshController.layoutState.isRefreshSuspendedForLockScreen)
        XCTAssertFalse(refreshController.layoutState.isAwaitingPostUnlockTopologySample)
        XCTAssertEqual(refreshController.layoutState.activeRefresh?.kind, .immediateRelayout)
        XCTAssertNil(refreshController.layoutState.pendingRefresh)
        let metrics = try XCTUnwrap(refreshController.endPerformanceCapture())
        XCTAssertEqual(metrics.refreshesEnqueued, 2)
        XCTAssertEqual(metrics.refreshesMerged, 1)
        XCTAssertEqual(metrics.refreshesStarted, 1)
        XCTAssertEqual(metrics.lockedRefreshDeferrals, 2)
    }

    func testRelockInvalidatesPriorPostUnlockTopologySample() {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        defer {
            refreshController.resetState()
            controller.isLockScreenActive = false
        }
        refreshController.beginPerformanceCapture()
        controller.isLockScreenActive = true
        refreshController.requestImmediateRelayout(reason: .layoutCommand)

        controller.isLockScreenActive = false
        XCTAssertTrue(refreshController.layoutState.isAwaitingPostUnlockTopologySample)
        controller.isLockScreenActive = true
        XCTAssertFalse(refreshController.layoutState.isAwaitingPostUnlockTopologySample)

        refreshController.resumeAfterPostUnlockTopologySample()
        XCTAssertTrue(refreshController.layoutState.isRefreshSuspendedForLockScreen)
        XCTAssertEqual(refreshController.performanceSnapshot()?.refreshesStarted, 0)

        controller.isLockScreenActive = false
        refreshController.resumeAfterPostUnlockTopologySample()

        XCTAssertFalse(refreshController.layoutState.isRefreshSuspendedForLockScreen)
        XCTAssertEqual(refreshController.performanceSnapshot()?.refreshesStarted, 1)
        _ = refreshController.endPerformanceCapture()
    }

    func testVisibilityRefreshesDuringFullRescanCoalesceIntoOnePendingCycle() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        AppVisibilityTrace.shared.beginCapture()
        defer { AppVisibilityTrace.shared.endCapture() }
        var actionRefreshKinds: [LayoutRefreshController.ScheduledRefreshKind] = []
        refreshController.layoutState.pendingRefresh = .init(
            kind: .fullRescan,
            reason: .appLaunched,
            rescanScope: .targeted(appPIDs: [901], nativeSpaceIds: [])
        )
        defer { refreshController.resetState() }

        refreshController.startNextRefreshIfNeeded()
        refreshController.enqueueRefresh(
            .init(
                kind: .visibilityRefresh,
                reason: .appHidden,
                postLayout: RefreshPostLayoutAction(action: {
                    if let kind = refreshController.layoutState.activeRefresh?.kind {
                        actionRefreshKinds.append(kind)
                    }
                })
            )
        )
        refreshController.enqueueRefresh(
            .init(
                kind: .visibilityRefresh,
                reason: .appUnhidden,
                postLayout: RefreshPostLayoutAction(action: {
                    if let kind = refreshController.layoutState.activeRefresh?.kind {
                        actionRefreshKinds.append(kind)
                    }
                })
            )
        )

        let active = try XCTUnwrap(refreshController.layoutState.activeRefresh)
        XCTAssertEqual(active.kind, .fullRescan)
        XCTAssertTrue(active.postLayoutActions.isEmpty)
        XCTAssertFalse(active.needsVisibilityReconciliation)

        let pending = try XCTUnwrap(refreshController.layoutState.pendingRefresh)
        XCTAssertEqual(pending.kind, .visibilityRefresh)
        XCTAssertEqual(pending.reason, .appUnhidden)
        XCTAssertEqual(pending.postLayoutActions.count, 2)

        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        XCTAssertEqual(actionRefreshKinds, [.visibilityRefresh, .visibilityRefresh])
        XCTAssertNil(refreshController.layoutState.activeRefresh)
        XCTAssertNil(refreshController.layoutState.pendingRefresh)
        let trace = AppVisibilityTrace.shared.dump()
        XCTAssertTrue(trace.contains("event=refresh visibility=hidden outcome=queued"))
        XCTAssertTrue(trace.contains("event=refresh visibility=visible outcome=coalesced"))
        XCTAssertTrue(trace.contains("event=refresh visibility=visible outcome=started"))
        XCTAssertTrue(trace.contains("event=refresh visibility=visible outcome=completed"))
    }
}
