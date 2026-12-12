// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class LayoutVisibilityApplicationTests: XCTestCase {
    func testWorkspaceInactiveRestoreOfHostedWindowGetsLayoutFrameWrite() async throws {
        let fixture = try HostedManagementFixture()
        defer { fixture.close() }
        let instance = try fixture.open()
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        try fixture.hide(instance)
        let hiddenState = try XCTUnwrap(fixture.world.hiddenState(for: instance.token))
        XCTAssertTrue(hiddenState.workspaceInactive)
        let layoutFrame = CGRect(
            x: fixture.sourceMonitor.frame.minX + 77,
            y: fixture.sourceMonitor.frame.minY + 53,
            width: fixture.definition.contentSize.width,
            height: fixture.definition.contentSize.height
        )
        var diff = WorkspaceLayoutDiff()
        diff.restoreChanges.append(LayoutRestoreChange(token: instance.token, hiddenState: hiddenState))
        diff.frameChanges.append(LayoutFrameChange(token: instance.token, frame: layoutFrame, forceApply: false))
        fixture.clearOperations()

        XCTAssertTrue(
            fixture.controller.layoutRefreshController.executeLayoutPlan(
                Self.plan(workspaceId: fixture.source, monitor: fixture.sourceMonitor, diff: diff)
            )
        )

        let frameWrites = instance.window.operations.compactMap { operation -> CGRect? in
            if case let .frame(frame) = operation { return frame }
            return nil
        }
        XCTAssertFalse(frameWrites.isEmpty)
        XCTAssertTrue(frameWrites.allSatisfy { $0.minX == layoutFrame.minX }, "\(frameWrites)")
        XCTAssertEqual(instance.window.frame.minX, layoutFrame.minX)
        XCTAssertTrue(instance.window.isVisible)
        XCTAssertNil(fixture.world.hiddenState(for: instance.token))
    }

    func testRevealWritesOnlyThePositionWhenTheKnownSizeMatchesTheTarget() {
        let target = CGSize(width: 1200, height: 900)

        XCTAssertEqual(
            LayoutVisibilityApplication.revealComponents(requested: .all, targetSize: target, currentSize: target),
            .position
        )
        XCTAssertEqual(
            LayoutVisibilityApplication.revealComponents(
                requested: .all,
                targetSize: target,
                currentSize: CGSize(width: 1200 + FrameTolerance.frameWrite / 2, height: 900)
            ),
            .position
        )
    }

    func testRevealStillWritesTheSizeWhenItDiffersOrIsUnknown() {
        let target = CGSize(width: 1200, height: 900)

        XCTAssertEqual(
            LayoutVisibilityApplication.revealComponents(
                requested: .all, targetSize: target, currentSize: CGSize(width: 1000, height: 900)
            ),
            .all
        )
        XCTAssertEqual(
            LayoutVisibilityApplication.revealComponents(
                requested: .all, targetSize: target, currentSize: CGSize(width: 1200, height: 800)
            ),
            .all
        )
        XCTAssertEqual(
            LayoutVisibilityApplication.revealComponents(requested: .all, targetSize: target, currentSize: nil),
            .all
        )
    }

    func testRevealKeepsAnExplicitlyNarrowedWriteUntouched() {
        let target = CGSize(width: 1200, height: 900)

        XCTAssertEqual(
            LayoutVisibilityApplication.revealComponents(requested: .size, targetSize: target, currentSize: target),
            .size
        )
    }

    private static func plan(
        workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        diff: WorkspaceLayoutDiff
    ) -> WorkspaceLayoutPlan {
        WorkspaceLayoutPlan(
            workspaceId: workspaceId,
            monitor: LayoutMonitorSnapshot(
                monitorId: monitor.id,
                displayId: monitor.displayId,
                frame: monitor.frame,
                visibleFrame: monitor.visibleFrame,
                workingFrame: monitor.visibleFrame,
                fullscreenLayoutFrame: monitor.visibleFrame,
                scale: 1,
                orientation: monitor.autoOrientation
            ),
            sessionPatch: WorkspaceSessionPatch(workspaceId: workspaceId, viewportState: nil),
            diff: diff,
            isAnimationTick: true
        )
    }
}
