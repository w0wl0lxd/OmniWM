// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceBarWorkspaceSwitchRevealTests: XCTestCase {
    private let monitor = Monitor(
        id: .init(displayId: 7), displayId: 7,
        frame: CGRect(x: -800, y: -600, width: 800, height: 600),
        visibleFrame: CGRect(x: -780, y: -580, width: 760, height: 560),
        hasNotch: false, name: "Test"
    )

    private var awayFromTheBar: CGPoint {
        monitor.frame.center
    }

    func testAHeldBarStaysRevealedWithoutThePointerUntilTheHoldEnds() {
        let target = makeTarget()
        var state = WorkspaceBarAutoHideState()
        state.update(targets: [target], pointer: awayFromTheBar)
        XCTAssertTrue(state.revealed.isEmpty)

        state.hold(monitor.id)
        XCTAssertEqual(state.revealed, [monitor.id])
        state.update(targets: [target], pointer: awayFromTheBar)
        XCTAssertEqual(state.revealed, [monitor.id])

        state.release(monitor.id)
        XCTAssertTrue(state.held.isEmpty)
        state.update(targets: [target], pointer: awayFromTheBar)
        XCTAssertTrue(state.revealed.isEmpty)
    }

    func testReleasingAHoldKeepsABarThePointerStillRetains() {
        let target = makeTarget()
        var state = WorkspaceBarAutoHideState()
        state.hold(monitor.id)
        state.release(monitor.id)
        state.update(targets: [target], pointer: CGPoint(x: -400, y: 0))
        XCTAssertEqual(state.revealed, [monitor.id])
    }

    func testABarWithoutAHoldBehavesAsBefore() {
        let target = makeTarget()
        var state = WorkspaceBarAutoHideState()
        for pointer in [awayFromTheBar, CGPoint(x: -400, y: 0), awayFromTheBar] {
            state.update(targets: [target], pointer: pointer)
        }
        XCTAssertTrue(state.revealed.isEmpty)
        XCTAssertTrue(state.held.isEmpty)
    }

    func testResetAndReleaseAllDropEveryHold() {
        var state = WorkspaceBarAutoHideState()
        state.hold(monitor.id)
        state.releaseAll()
        XCTAssertTrue(state.held.isEmpty)
        XCTAssertEqual(state.revealed, [monitor.id])
        state.hold(monitor.id)
        state.reset()
        XCTAssertTrue(state.held.isEmpty)
        XCTAssertTrue(state.revealed.isEmpty)
    }

    func testTheTrackerReportsOnlyARealSwitchOnADisplayItHasSeen() {
        let first = WorkspaceDescriptor.ID()
        let second = WorkspaceDescriptor.ID()
        var tracker = WorkspaceBarWorkspaceSwitchTracker()
        XCTAssertFalse(tracker.didSwitch(on: monitor.id, to: first))
        XCTAssertFalse(tracker.didSwitch(on: monitor.id, to: first))
        XCTAssertTrue(tracker.didSwitch(on: monitor.id, to: second))
        XCTAssertFalse(tracker.didSwitch(on: monitor.id, to: second))
        XCTAssertFalse(tracker.didSwitch(on: monitor.id, to: nil))
        XCTAssertFalse(tracker.didSwitch(on: monitor.id, to: first))
    }

    func testTheTrackerForgetsDisplaysThatLeave() {
        let first = WorkspaceDescriptor.ID()
        let second = WorkspaceDescriptor.ID()
        var tracker = WorkspaceBarWorkspaceSwitchTracker()
        XCTAssertFalse(tracker.didSwitch(on: monitor.id, to: first))
        tracker.prune(keeping: [])
        XCTAssertFalse(tracker.didSwitch(on: monitor.id, to: second))
    }

    func testTheHoldEndsThroughTheScheduledDelay() async throws {
        let delays = WorkspaceBarAutoHideDelays()
        delays.sleep = { _ in }
        var fired = 0
        delays.schedule(
            revealing: false,
            for: monitor.id,
            afterMilliseconds: WorkspaceBarWorkspaceSwitchTracker.holdMilliseconds
        ) { fired += 1 }
        let task = try XCTUnwrap(delays.pending[monitor.id]?.task)
        await task.value
        XCTAssertEqual(fired, 1)
        XCTAssertTrue(delays.pendingIds.isEmpty)
    }

    func testTheSwitchRevealKeyIsOffUnlessTheStyleSetsIt() {
        let settings = WorkspaceBarSettings()
        settings.autoHide = true
        XCTAssertFalse(settings.resolved(for: monitor).revealOnWorkspaceSwitch)
        settings.update(
            MonitorBarSettings(
                monitorName: monitor.name,
                monitorDisplayId: monitor.displayId,
                revealOnWorkspaceSwitch: true
            ),
            for: monitor
        )
        XCTAssertTrue(settings.resolved(for: monitor).revealOnWorkspaceSwitch)
    }

    func testOverviewHidesTheBarOnlyWhenTheKeyIsSet() {
        var resolved = WorkspaceBarSettings().resolved(for: monitor)
        XCTAssertFalse(WMController.workspaceBarHidesForOverview(resolved, isOverviewOpen: true))
        resolved.hideOnOverview = true
        XCTAssertTrue(WMController.workspaceBarHidesForOverview(resolved, isOverviewOpen: true))
        XCTAssertFalse(WMController.workspaceBarHidesForOverview(resolved, isOverviewOpen: false))
    }

    private func makeTarget() -> WorkspaceBarAutoHideTarget {
        let settings = WorkspaceBarSettings()
        settings.position = .overlappingMenuBar
        settings.notchMode = .off
        let resolved = settings.resolved(for: monitor)
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
        return WorkspaceBarAutoHideTarget(
            monitor: monitor,
            frames: [geometry.frame(fittingLength: 200, monitor: monitor, resolved: resolved)],
            resolved: resolved, isVisible: false, isPinned: false
        )
    }
}
