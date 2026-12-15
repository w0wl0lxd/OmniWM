// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class LayoutMotionRefreshWave2Tests: XCTestCase {
    private final class ExecutionOrderBox: @unchecked Sendable {
        var order: [String] = []
    }

    private struct MergeUpgradeCase {
        let label: String
        let firstKind: LayoutRefreshController.ScheduledRefreshKind
        let firstReason: RefreshReason
        let secondKind: LayoutRefreshController.ScheduledRefreshKind
        let secondReason: RefreshReason
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-06

    func testRefreshMergePreservesPostLayoutActionOrderAcrossUpgrades() throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refresh = controller.layoutRefreshController
        defer {
            refresh.resetState()
            controller.isLockScreenActive = false
        }
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))

        let cases: [MergeUpgradeCase] = [
            .init(
                label: "visibility -> immediateRelayout",
                firstKind: .visibilityRefresh, firstReason: .appHidden,
                secondKind: .immediateRelayout, secondReason: .layoutCommand
            ),
            .init(
                label: "visibility -> windowRemoval",
                firstKind: .visibilityRefresh, firstReason: .appHidden,
                secondKind: .windowRemoval, secondReason: .windowDestroyed
            ),
            .init(
                label: "relayout -> immediateRelayout",
                firstKind: .relayout, firstReason: .layoutConfigChanged,
                secondKind: .immediateRelayout, secondReason: .layoutCommand
            ),
            .init(
                label: "relayout -> windowRemoval",
                firstKind: .relayout, firstReason: .layoutConfigChanged,
                secondKind: .windowRemoval, secondReason: .windowDestroyed
            ),
            .init(
                label: "immediateRelayout -> windowRemoval",
                firstKind: .immediateRelayout, firstReason: .layoutCommand,
                secondKind: .windowRemoval, secondReason: .windowDestroyed
            )
        ]

        for testCase in cases {
            try assertMergeUpgradeOrder(testCase, controller: controller, workspaceId: workspaceId)
        }
    }

    private func assertMergeUpgradeOrder(
        _ testCase: MergeUpgradeCase,
        controller: WMController,
        workspaceId: WorkspaceDescriptor.ID
    ) throws {
        let refresh = controller.layoutRefreshController
        refresh.resetState()
        controller.isLockScreenActive = true
        let orderBox = ExecutionOrderBox()

        refresh.enqueueRefresh(.init(
            kind: testCase.firstKind,
            reason: testCase.firstReason,
            affectedWorkspaceIds: [workspaceId],
            postLayout: RefreshPostLayoutAction(action: { orderBox.order.append("older") })
        ))
        refresh.enqueueRefresh(.init(
            kind: testCase.secondKind,
            reason: testCase.secondReason,
            affectedWorkspaceIds: [workspaceId],
            postLayout: RefreshPostLayoutAction(action: { orderBox.order.append("newer") })
        ))

        let pending = try XCTUnwrap(refresh.layoutState.pendingRefresh, testCase.label)
        XCTAssertEqual(pending.postLayoutActions.count, 2, testCase.label)
        for action in pending.postLayoutActions {
            action.runIfCurrent(using: controller.workspaceManager)
        }
        XCTAssertEqual(orderBox.order, ["older", "newer"], testCase.label)
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-10

    func testFloatingNativeFullscreenRestoreDoesNotLeakFrameApplyToken() throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refresh = controller.layoutRefreshController
        defer { refresh.resetState() }
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let oldToken = WindowToken(pid: 740_001, windowId: 740_101)
        let newToken = WindowToken(pid: 740_001, windowId: 740_102)
        _ = WindowAdmissionTestSupport.track(oldToken, in: workspaceId, controller: controller)
        XCTAssertTrue(controller.workspaceManager.setWindowMode(.floating, for: oldToken))
        XCTAssertTrue(controller.workspaceManager.markNativeFullscreenSuspended(oldToken))

        refresh.restoreNativeFullscreenAfterStructuralReplacement(from: oldToken, to: newToken, appFullscreen: false)

        XCTAssertFalse(refresh.nativeFullscreenRestoredFrameApplyTokens.contains(oldToken))
        XCTAssertFalse(refresh.consumeNativeFullscreenRestoredFrameApply(for: oldToken))

        refresh.markNativeFullscreenRestoredForFrameApply(oldToken)
        XCTAssertFalse(refresh.nativeFullscreenRestoredFrameApplyTokens.contains(oldToken))

        let tilingToken = WindowToken(pid: 740_002, windowId: 740_201)
        let floatingReplacement = WindowToken(pid: 740_002, windowId: 740_202)
        _ = WindowAdmissionTestSupport.track(tilingToken, in: workspaceId, controller: controller)
        _ = WindowAdmissionTestSupport.track(floatingReplacement, in: workspaceId, controller: controller)
        XCTAssertTrue(controller.workspaceManager.setWindowMode(.floating, for: floatingReplacement))

        refresh.markNativeFullscreenRestoredForFrameApply(tilingToken)
        XCTAssertTrue(refresh.nativeFullscreenRestoredFrameApplyTokens.contains(tilingToken))
        refresh.rekeyNativeFullscreenRestoredFrameApply(from: tilingToken, to: floatingReplacement)
        XCTAssertFalse(refresh.nativeFullscreenRestoredFrameApplyTokens.contains(tilingToken))
        XCTAssertFalse(refresh.nativeFullscreenRestoredFrameApplyTokens.contains(floatingReplacement))
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-11

    func testFailedWorkspaceInactiveFloatingRestoreReArmsHiddenState() throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refresh = controller.layoutRefreshController
        defer { refresh.resetState() }
        let monitor = Monitor(
            id: Monitor.ID(displayId: 741),
            displayId: 741,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            hasNotch: false,
            name: "Wave2 Floating Restore"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let token = WindowToken(pid: 741_001, windowId: 741_101)
        let axRef = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        XCTAssertTrue(controller.workspaceManager.setWindowMode(.floating, for: token))
        let targetFrame = CGRect(x: 120, y: 120, width: 520, height: 380)
        controller.workspaceManager.updateFloatingGeometry(
            frame: targetFrame, for: token, referenceMonitor: monitor, restoreToFloating: true
        )
        let hiddenState = HiddenState(
            proportionalPosition: CGPoint(x: 0.25, y: 0.25),
            referenceMonitorId: monitor.id,
            reason: .workspaceInactive
        )
        controller.workspaceManager.setHiddenState(hiddenState, for: token)

        XCTAssertEqual(refresh.restoreWorkspaceInactiveFloatingWindows(activeWorkspaceIds: [workspaceId]), 1)
        XCTAssertNil(controller.workspaceManager.hiddenState(for: token))

        let failedResult = makeFloatingRestoreResult(
            token: token, axRef: axRef, targetFrame: targetFrame,
            observedFrame: nil, failureReason: .positionWriteFailed(.cannotComplete)
        )
        refresh.handleWorkspaceInactiveFloatingRestoreTerminalResult(
            failedResult, restoredHiddenStatesByToken: [token: hiddenState]
        )
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: token), hiddenState)

        controller.workspaceManager.setHiddenState(nil, for: token)
        let onScreenMismatch = makeFloatingRestoreResult(
            token: token, axRef: axRef, targetFrame: targetFrame,
            observedFrame: CGRect(x: 120, y: 120, width: 520, height: 420),
            failureReason: .verificationMismatch
        )
        refresh.handleWorkspaceInactiveFloatingRestoreTerminalResult(
            onScreenMismatch, restoredHiddenStatesByToken: [token: hiddenState]
        )
        XCTAssertNil(controller.workspaceManager.hiddenState(for: token))
    }

    private func makeFloatingRestoreResult(
        token: WindowToken,
        axRef: AXWindowRef,
        targetFrame: CGRect,
        observedFrame: CGRect?,
        failureReason: AXFrameWriteFailureReason?
    ) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: 1,
            pid: token.pid,
            windowId: token.windowId,
            expectedWindow: axRef,
            targetFrame: targetFrame,
            currentFrameHint: nil,
            writeResult: AXFrameWriteResult(
                observedFrame: observedFrame,
                writeOrder: .sizeThenPosition,
                sizeError: .success,
                positionError: failureReason == nil ? .success : .cannotComplete,
                failureReason: failureReason
            )
        )
    }

    // MARK: - W1-D09-CAPTURE-CLIPBOARD-BRIDGES-13

    func testPictureStreamSessionRequestClampsInvalidAndHugeDimensions() {
        let token = WindowToken(pid: 745_001, windowId: 745_101)

        let nanRequest = NiriPictureStreamSession.Request(
            token: token, size: CGSize(width: CGFloat.nan, height: CGFloat.infinity), scale: 2.0
        )
        XCTAssertEqual(nanRequest.pixelWidth, 1)
        XCTAssertEqual(nanRequest.pixelHeight, 1)

        let badScaleRequest = NiriPictureStreamSession.Request(
            token: token, size: CGSize(width: 400, height: 300), scale: 0
        )
        XCTAssertEqual(badScaleRequest.pixelWidth, 1)
        XCTAssertEqual(badScaleRequest.pixelHeight, 1)

        let hugeRequest = NiriPictureStreamSession.Request(
            token: token, size: CGSize(width: 1e20, height: 50_000), scale: 2.0
        )
        XCTAssertEqual(hugeRequest.pixelWidth, 16_384)
        XCTAssertEqual(hugeRequest.pixelHeight, 16_384)

        let normalRequest = NiriPictureStreamSession.Request(
            token: token, size: CGSize(width: 320.2, height: 180.0), scale: 2.0
        )
        XCTAssertEqual(normalRequest.pixelWidth, 641)
        XCTAssertEqual(normalRequest.pixelHeight, 360)
    }
}
