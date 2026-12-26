// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceSwitchParkOrderingTests: XCTestCase {
    private let displayId: CGDirectDisplayID = 818
    private let outgoingPid: pid_t = 818_001
    private let outgoingWindowId = 818_101
    private let incomingPid: pid_t = 818_002
    private let incomingWindowId = 818_102

    func testOutgoingParkWaitsForIncomingFrameWrite() throws {
        let staged = try stageWorkspaceSwitch()

        staged.controller.axManager.handleFrameApplyResults([
            WindowAdmissionTestSupport.successfulFrameResult(request: staged.incomingWrite)
        ])

        XCTAssertNil(staged.controller.axManager.pendingParkFrameRequest(for: staged.outgoing.windowId))
    }

    func testOutgoingParkKeepsWaitingWhileIncomingWriteRetries() throws {
        let staged = try stageWorkspaceSwitch()

        staged.controller.axManager.handleFrameApplyResults([
            WindowAdmissionTestSupport.verificationMismatchFrameResult(
                request: staged.incomingWrite,
                observed: staged.incomingParkedFrame
            )
        ])

        XCTAssertNotNil(staged.controller.axManager.pendingParkFrameRequest(for: staged.outgoing.windowId))
    }

    func testSameSizeRevealParksOutgoingViaSkyLightInTheSamePass() throws {
        let staged = try stageWorkspaceSwitch()

        XCTAssertEqual(staged.skyLightParkTrace(for: staged.outgoing).count, 1, staged.trace)
        XCTAssertNotNil(staged.controller.axManager.pendingParkFrameRequest(for: staged.outgoing.windowId))
    }

    func testSizeChangingRevealKeepsTheOutgoingSkyLightParkDeferred() throws {
        let enlarged = CGRect(x: 100, y: 16, width: 1300, height: 900)
        let staged = try stageWorkspaceSwitch(incomingPendingFrame: enlarged)

        XCTAssertTrue(staged.skyLightParkTrace(for: staged.outgoing).isEmpty, staged.trace)
        XCTAssertNotNil(staged.controller.axManager.pendingParkFrameRequest(for: staged.outgoing.windowId))
    }

    func testWindowOpenedOnAHiddenWorkspaceParksBeforeAVisibleResizeSettles() throws {
        let fixture = try showFirstWorkspace()
        let controller = fixture.controller
        _ = try fixture.track(pid: incomingPid, windowId: incomingWindowId, in: fixture.visible, resizing: true)
        let arrival = try fixture.track(pid: outgoingPid, windowId: outgoingWindowId, in: fixture.hidden)

        let parks = fixture.hidePassParks(of: arrival)

        XCTAssertEqual(parks, 1)
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: arrival)?.workspaceInactive, true)
        XCTAssertTrue(controller.axManager.isAwaitingFrameWrite(incomingWindowId))
        XCTAssertTrue(controller.axManager.deferredParkRequests.isEmpty)
        XCTAssertTrue(controller.axManager.deferredParkSkyLightPositionsByWindowId.isEmpty)
    }

    func testSwitchKeepsAnUnplacedOutgoingWindowUntilTheRevealResizes() throws {
        let fixture = try showFirstWorkspace()
        let controller = fixture.controller
        let outgoing = try fixture.track(pid: outgoingPid, windowId: outgoingWindowId, in: fixture.visible)
        XCTAssertNil(controller.axManager.lastAppliedFrame(for: outgoingWindowId))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(fixture.hidden, on: fixture.monitorId))
        _ = try fixture.track(pid: incomingPid, windowId: incomingWindowId, in: fixture.hidden, resizing: true)

        XCTAssertEqual(fixture.hidePassParks(of: outgoing), 0)
        XCTAssertEqual(controller.axManager.deferredParkRequests.map(\.windowId), [outgoingWindowId])

        XCTAssertEqual(fixture.hidePassParks(of: outgoing), 0)
        XCTAssertEqual(controller.axManager.deferredParkRequests.map(\.windowId), [outgoingWindowId])
    }

    func testTitleChangePreservesPendingIncomingFrameWrite() throws {
        let staged = try stageWorkspaceSwitch()
        let controller = staged.controller
        let write = staged.incomingWrite
        let incoming = WindowToken(pid: write.pid, windowId: write.windowId)
        let newTitle = staged.incomingTitle + " renamed"
        XCTAssertEqual(
            controller.workspaceManager.managedReplacementMetadata(for: incoming)?.title,
            staged.incomingTitle
        )
        controller.axEventHandler.windowTitleProvider = { _ in newTitle }

        controller.axEventHandler.handleWindowTitleChanged(windowId: UInt32(write.windowId), pid: write.pid)

        XCTAssertEqual(controller.workspaceManager.managedReplacementMetadata(for: incoming)?.title, newTitle)
        XCTAssertEqual(controller.axManager.pendingFrameWrite(for: write.windowId), staged.incomingFrame)
        XCTAssertNotNil(controller.axManager.pendingParkFrameRequest(for: staged.outgoing.windowId))

        controller.axManager.handleFrameApplyResults([WindowAdmissionTestSupport.successfulFrameResult(request: write)])

        XCTAssertEqual(controller.axManager.lastAppliedFrame(for: write.windowId), staged.incomingFrame)
        XCTAssertNil(controller.axManager.pendingParkFrameRequest(for: staged.outgoing.windowId))
    }

    private struct ShownWorkspace {
        let controller: WMController
        let monitorId: Monitor.ID
        let visible: WorkspaceDescriptor.ID
        let hidden: WorkspaceDescriptor.ID
        let frame: CGRect

        @MainActor
        func track(
            pid: pid_t, windowId: Int, in workspaceId: WorkspaceDescriptor.ID, resizing: Bool = false
        ) throws -> WindowToken {
            let axRef = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId)
            let token = controller.workspaceManager.addWindow(axRef, pid: pid, windowId: windowId, to: workspaceId)
            if resizing {
                let enlarged = CGRect(x: frame.minX, y: frame.minY, width: frame.width + 100, height: frame.height)
                _ = try XCTUnwrap(controller.axManager.stageFrameWrite(
                    for: AXFrameApplicationTarget(pid: pid, window: axRef, frame: enlarged)
                ))
            }
            return token
        }

        @MainActor
        func hidePassParks(of token: WindowToken) -> Int {
            FrameApplyTrace.shared.beginCapture()
            defer { FrameApplyTrace.shared.endCapture() }
            controller.layoutRefreshController.hideInactiveWorkspacesSync()
            return FrameApplyTrace.shared.dump().split(separator: "\n").filter {
                $0.contains("win=\(token.windowId) ") && $0.contains("outcome=sls-park-submission/")
            }.count
        }
    }

    private func showFirstWorkspace() throws -> ShownWorkspace {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMWorkspaceSwitchParkOrderingTests")
        let monitor = parkOrderingMonitor()
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let visible = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let hidden = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let frame = CGRect(x: 100, y: 16, width: 1200, height: 900)
        controller.layoutRefreshController.fastFrameProvider = { _, _ in frame }
        controller.layoutRefreshController.hideInactiveWorkspacesSync()
        return ShownWorkspace(
            controller: controller, monitorId: monitor.id, visible: visible, hidden: hidden, frame: frame
        )
    }

    private func parkOrderingMonitor() -> Monitor {
        Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
            hasNotch: false,
            name: "ParkOrdering"
        )
    }

    private struct StagedSwitch {
        let controller: WMController
        let outgoing: WindowToken
        let incomingWrite: AXFrameApplicationRequest
        let incomingFrame: CGRect
        let incomingTitle: String
        let incomingParkedFrame: CGRect
        let trace: String

        func skyLightParkTrace(for token: WindowToken) -> [Substring] {
            trace.split(separator: "\n").filter {
                $0.contains("win=\(token.windowId) ") && $0.contains("outcome=sls-park-submission/")
            }
        }
    }

    private func stageWorkspaceSwitch(incomingPendingFrame: CGRect? = nil) throws -> StagedSwitch {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMWorkspaceSwitchParkOrderingTests")
        let monitor = parkOrderingMonitor()
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let outgoingWorkspace = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let incomingWorkspace = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")

        let outgoingRef = AXWindowRef(element: AXUIElementCreateApplication(outgoingPid), windowId: outgoingWindowId)
        let outgoing = controller.workspaceManager.addWindow(
            outgoingRef, pid: outgoingPid, windowId: outgoingWindowId, to: outgoingWorkspace
        )
        let incomingTitle = "Original title"
        let incomingRef = AXWindowRef(element: AXUIElementCreateApplication(incomingPid), windowId: incomingWindowId)
        _ = controller.workspaceManager.addWindow(
            incomingRef, pid: incomingPid, windowId: incomingWindowId, to: incomingWorkspace,
            managedReplacementMetadata: .init(workspaceId: incomingWorkspace, mode: .tiling, title: incomingTitle)
        )
        let onscreenFrame = CGRect(x: 100, y: 16, width: 1200, height: 900)
        controller.layoutRefreshController.fastFrameProvider = { _, _ in onscreenFrame }

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(incomingWorkspace, on: monitor.id))
        let incomingWrite = try XCTUnwrap(controller.axManager.stageFrameWrite(
            for: AXFrameApplicationTarget(
                pid: incomingPid, window: incomingRef, frame: incomingPendingFrame ?? onscreenFrame
            )
        ))
        FrameApplyTrace.shared.beginCapture()
        controller.layoutRefreshController.hideInactiveWorkspacesSync()
        let trace = FrameApplyTrace.shared.dump()
        FrameApplyTrace.shared.endCapture()
        let parkedOrigin = try XCTUnwrap(controller.layoutRefreshController.liveFrameHideOrigin(
            for: onscreenFrame,
            monitor: monitor,
            side: controller.layoutRefreshController.preferredHideSide(for: monitor),
            reason: .workspaceInactive
        ))

        XCTAssertEqual(controller.workspaceManager.hiddenState(for: outgoing)?.workspaceInactive, true)
        XCTAssertNotNil(controller.axManager.pendingParkFrameRequest(for: outgoing.windowId))
        return StagedSwitch(
            controller: controller,
            outgoing: outgoing,
            incomingWrite: incomingWrite,
            incomingFrame: incomingPendingFrame ?? onscreenFrame,
            incomingTitle: incomingTitle,
            incomingParkedFrame: CGRect(origin: parkedOrigin, size: onscreenFrame.size),
            trace: trace
        )
    }
}
