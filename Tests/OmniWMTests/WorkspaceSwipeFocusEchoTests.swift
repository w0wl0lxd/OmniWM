// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceSwipeFocusEchoTests: XCTestCase {
    @MainActor private struct Fixture {
        let controller: WMController
        let workspaceId: WorkspaceDescriptor.ID
        let monitor: Monitor
        let target: NiriWindow

        var pendingRefreshReason: RefreshReason? {
            controller.layoutRefreshController.layoutState.pendingRefresh?.reason
        }

        func place(_ frame: CGRect) {
            target.frame = frame
            target.renderedFrame = frame
        }

        func deliverEcho(origin: ManagedFocusOrigin) throws -> UInt64 {
            controller.focusWindow(target.token, origin: origin)
            controller.layoutRefreshController.layoutState.pendingRefresh = nil
            let plannedSeq = controller.workspaceManager.worldSeq
            let entry = try XCTUnwrap(controller.workspaceManager.entry(for: target.token))
            controller.axEventHandler.handleManagedAppActivation(
                entry: entry, isWorkspaceActive: true, appFullscreen: false
            )
            return plannedSeq
        }
    }

    private let visibleFrame = CGRect(x: 400, y: 100, width: 300, height: 200)
    private let offscreenFrame = CGRect(x: 1_200, y: 100, width: 300, height: 200)

    func testSwipeHandoffEchoOfVisibleTargetDoesNotRelayout() throws {
        try withFixture { fixture in
            fixture.place(visibleFrame)

            _ = try fixture.deliverEcho(origin: .workspaceSwipeHandoff)

            XCTAssertNotEqual(fixture.pendingRefreshReason, .layoutCommand)
            XCTAssertEqual(
                fixture.controller.workspaceManager.niriViewportState(for: fixture.workspaceId).selectedNodeId,
                fixture.target.id
            )
        }
    }

    func testKeyboardEchoOfVisibleTargetStillRelayouts() throws {
        try withFixture { fixture in
            fixture.place(visibleFrame)

            let plannedSeq = try fixture.deliverEcho(origin: .keyboardOrProgrammatic)

            XCTAssertEqual(fixture.pendingRefreshReason, .layoutCommand)
            XCTAssertFalse(fixture.controller.workspaceManager.isSeqCurrent(
                plannedSeq, for: fixture.workspaceId, domains: .layout
            ))
        }
    }

    func testRepeatedKeyboardEchoOfSettledTargetConfirmsFocusWithoutRelayout() throws {
        try withFixture { fixture in
            fixture.place(visibleFrame)
            _ = try fixture.deliverEcho(origin: .keyboardOrProgrammatic)
            XCTAssertEqual(fixture.pendingRefreshReason, .layoutCommand)
            let manager = fixture.controller.workspaceManager
            let settled = manager.niriViewportState(for: fixture.workspaceId)

            _ = try fixture.deliverEcho(origin: .keyboardOrProgrammatic)

            XCTAssertNotEqual(fixture.pendingRefreshReason, .layoutCommand)
            XCTAssertEqual(manager.niriViewportState(for: fixture.workspaceId), settled)
            XCTAssertEqual(manager.nativeManagedFocusToken, fixture.target.token)
            XCTAssertNil(fixture.controller.intentLedger.activeManagedRequest)
        }
    }

    func testKeyboardEchoThatClearsAGestureOffsetStillRelayouts() throws {
        try withFixture { fixture in
            fixture.place(visibleFrame)
            _ = try fixture.deliverEcho(origin: .keyboardOrProgrammatic)
            let manager = fixture.controller.workspaceManager
            var state = manager.niriViewportState(for: fixture.workspaceId)
            state.preservesGestureOffset = true
            manager.updateNiriViewportState(state, for: fixture.workspaceId)

            _ = try fixture.deliverEcho(origin: .keyboardOrProgrammatic)

            XCTAssertEqual(fixture.pendingRefreshReason, .layoutCommand)
            XCTAssertFalse(manager.niriViewportState(for: fixture.workspaceId).preservesGestureOffset)
        }
    }

    func testSwipeHandoffEchoOfOffscreenTargetStillRelayouts() throws {
        try withFixture { fixture in
            fixture.place(offscreenFrame)

            _ = try fixture.deliverEcho(origin: .workspaceSwipeHandoff)

            XCTAssertEqual(fixture.pendingRefreshReason, .layoutCommand)
        }
    }

    func testSwipeHandoffEchoOfUnplacedTargetStillRelayouts() throws {
        try withFixture { fixture in
            fixture.target.frame = nil
            fixture.target.renderedFrame = nil

            _ = try fixture.deliverEcho(origin: .workspaceSwipeHandoff)

            XCTAssertEqual(fixture.pendingRefreshReason, .layoutCommand)
        }
    }

    func testSwipeHandoffOriginMergesBetweenPrimaryNavigationAndPointerOrigins() {
        let workspaceId = WorkspaceDescriptor.ID()
        let token = WindowToken(pid: 100, windowId: 42)
        let cases: [(current: ManagedFocusOrigin, incoming: ManagedFocusOrigin, expected: ManagedFocusOrigin)] = [
            (.workspaceSwipeHandoff, .workspaceSwipeHandoff, .workspaceSwipeHandoff),
            (.workspaceSwipeHandoff, .keyboardOrProgrammatic, .keyboardOrProgrammatic),
            (.keyboardOrProgrammatic, .workspaceSwipeHandoff, .keyboardOrProgrammatic),
            (.workspaceSwipeHandoff, .primaryNavigation, .primaryNavigation),
            (.primaryNavigation, .workspaceSwipeHandoff, .primaryNavigation),
            (.workspaceSwipeHandoff, .pointerSelection, .workspaceSwipeHandoff),
            (.pointerSelection, .workspaceSwipeHandoff, .workspaceSwipeHandoff),
            (.workspaceSwipeHandoff, .viewportGesture, .workspaceSwipeHandoff),
            (.viewportGesture, .workspaceSwipeHandoff, .workspaceSwipeHandoff),
            (.workspaceSwipeHandoff, .pointerHover, .workspaceSwipeHandoff),
            (.pointerHover, .workspaceSwipeHandoff, .workspaceSwipeHandoff),
            (.workspaceSwipeHandoff, .focusFollowsMouse, .workspaceSwipeHandoff),
            (.focusFollowsMouse, .workspaceSwipeHandoff, .workspaceSwipeHandoff)
        ]

        for (current, incoming, expected) in cases {
            let ledger = IntentLedger()
            let initial = ledger.beginManagedRequest(token: token, workspaceId: workspaceId, origin: current)
            let merged = ledger.beginManagedRequest(token: token, workspaceId: workspaceId, origin: incoming)

            XCTAssertEqual(merged.requestId, initial.requestId)
            XCTAssertEqual(merged.origin, expected, "\(current) + \(incoming)")
        }
    }

    func testSwipeHandoffOriginKeepsKeyboardWarpAndScopesViewportPreservation() {
        let origin = ManagedFocusOrigin.workspaceSwipeHandoff

        XCTAssertTrue(origin.allowsMouseToFocusedWarp)
        XCTAssertFalse(origin.allowsSameAppHandoff)
        XCTAssertFalse(origin.preservesViewportOnActivation)
        XCTAssertTrue(origin.preservesVisibleViewportOnSwipeHandoffActivation)
        for other: ManagedFocusOrigin in [
            .keyboardOrProgrammatic,
            .primaryNavigation,
            .pointerSelection,
            .viewportGesture,
            .pointerHover,
            .focusFollowsMouse
        ] {
            XCTAssertFalse(other.preservesVisibleViewportOnSwipeHandoffActivation, "\(other)")
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "WorkspaceSwipeFocusEchoTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        defer { controller.layoutRefreshController.resetState() }
        controller.settings.niri.centerFocusedColumn = .never
        controller.motionPolicy.animationsEnabled = false
        let frame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let monitor = Monitor(
            id: .init(displayId: 986_301), displayId: 986_301,
            frame: frame, visibleFrame: frame, hasNotch: false, name: "Swipe Echo"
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
        var nodes: [NiriWindow] = []
        for index in 0 ..< 2 {
            let token = WindowToken(pid: pid_t(986_311 + index), windowId: 986_321 + index)
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
            manager.withEngineMutationScope {
                nodes.append(engine.addWindow(token: token, to: workspaceId, afterSelection: nodes.last?.id))
            }
        }
        manager.updateNiriViewportState(
            ViewportState(activeColumnIndex: 0, viewOffset: 0, selectedNodeId: nodes[0].id), for: workspaceId
        )
        XCTAssertTrue(manager.confirmManagedFocus(nodes[0].token, in: workspaceId, activateWorkspaceOnMonitor: false))
        controller.layoutRefreshController.resetState()
        let blocker = try LayoutRefreshTestSupport.block(controller, in: workspaceId, reason: .layoutCommand)
        defer { LayoutRefreshTestSupport.unblock(controller, blocker: blocker) }
        try body(Fixture(controller: controller, workspaceId: workspaceId, monitor: monitor, target: nodes[1]))
    }
}
