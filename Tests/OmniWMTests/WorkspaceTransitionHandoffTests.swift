// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceTransitionHandoffTests: XCTestCase {
    func testTransitionHandoffWithoutPlacementCallbacksFocusesWithTheHandoffOrigin() async throws {
        let (controller, workspaceId, monitor) = try await makeController()
        defer { controller.layoutRefreshController.resetState() }

        controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: workspaceId,
            monitor: monitor,
            startScrollAnimation: false
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        let request = try XCTUnwrap(controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(request.origin, .workspaceSwipeHandoff)
    }

    func testTransitionHandoffWithPlacementCallbacksKeepsTheHandoffOrigin() async throws {
        let (controller, workspaceId, monitor) = try await makeController()
        defer { controller.layoutRefreshController.resetState() }

        controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: workspaceId,
            monitor: monitor,
            startScrollAnimation: false,
            placementSubmitted: {},
            placementInvalidated: {}
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        let request = try XCTUnwrap(controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(request.origin, .workspaceSwipeHandoff)
    }

    private func makeController() async throws -> (WMController, WorkspaceDescriptor.ID, Monitor) {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "WorkspaceTransitionHandoffTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        controller.motionPolicy.animationsEnabled = false
        let frame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let monitor = Monitor(
            id: .init(displayId: 986_401), displayId: 986_401,
            frame: frame, visibleFrame: frame, hasNotch: false, name: "Transition Handoff"
        )
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(
                name: "1", monitorAssignment: .specificDisplay(OutputId(from: monitor)), layoutType: .niri
            )
        ]
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        manager.applySettings()
        let workspaceId = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        _ = manager.focusWorkspace(named: "1")
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)
        var previous: NiriWindow?
        for index in 0 ..< 2 {
            let token = WindowToken(pid: pid_t(986_411 + index), windowId: 986_421 + index)
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
            manager.withEngineMutationScope {
                previous = engine.addWindow(token: token, to: workspaceId, afterSelection: previous?.id)
            }
        }
        controller.layoutRefreshController.layoutState.hasCompletedInitialRefresh = true
        // Settle the admission refreshes and any focus they requested, so the commit under test is the
        // only refresh in flight and the only source of the active focus request.
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        _ = controller.intentLedger.cancelManagedRequest()
        return (controller, workspaceId, monitor)
    }
}
