// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class NiriSeamlessMovementTests: XCTestCase {
    private final class RecordingBorderPanel: BorderLayerPanel {
        override func orderFront(_: Any?) {}

        override func moveInWindowServer(to _: CGRect) -> Bool {
            true
        }

        override func reshapeInWindowServer(to _: CGRect) -> Bool {
            true
        }
    }

    private func installRecordingReconciler(
        on controller: WMController,
        screenFrame: CGRect,
        onPanelCreated: @escaping @MainActor (BorderLayerPanel) -> Void
    ) -> SurfaceReconciler {
        let applier = BorderSurfaceApplier(
            borderWindowOperations: BorderWindow.Operations(
                createLayerPanel: { frame in
                    _ = NSApplication.shared
                    guard let panel = RecordingBorderPanel(frame: frame, prefersNativeRim: false) else {
                        return nil
                    }
                    panel.gradientStrokeLayer.superlayer?.speed = .zero
                    panel.borderLayer.speed = .zero
                    onPanelCreated(panel)
                    return panel
                },
                excludeFromScreencaptureSelection: { _ in },
                queryWindowInfoDeferred: { _ in nil },
                backingScaleForFrame: { _ in BorderWindow.Display(scale: 1, screenFrame: screenFrame) },
                orderWindow: { _, _, _ in },
                orderPanel: { _, _, _ in }
            ),
            cornerSampleProvider: { _ in nil }
        )
        let reconciler = SurfaceReconciler(controller: controller, borderApplier: applier)
        controller.surfaceReconciler.cleanup()
        controller.setSurfaceReconcilerForTesting(reconciler)
        reconciler.frameRegistrationsAvailableForTesting = true
        controller.hasStartedServices = true
        return reconciler
    }

    func testSameWorkspaceNavigationUsesLiveMotionSnapshotWhenNotSettling() throws {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "NiriSeamlessMovementTests-SameWsGlide",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        defer { controller.layoutRefreshController.resetState() }
        controller.motionPolicy.animationsEnabled = true
        controller.settings.niri.centerFocusedColumn = .never
        let frame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let monitor = Monitor(
            id: .init(displayId: 988_101), displayId: 988_101,
            frame: frame, visibleFrame: frame, hasNotch: false, name: "Seamless Glide"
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
        for index in 0 ..< 4 {
            let token = WindowToken(pid: pid_t(988_111 + index), windowId: 988_121 + index)
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
            manager.withEngineMutationScope {
                let node = engine.addWindow(token: token, to: workspaceId, afterSelection: nodes.last?.id)
                engine.column(of: node)?.width = .proportion(0.5)
                nodes.append(node)
            }
        }
        manager.updateNiriViewportState(
            ViewportState(activeColumnIndex: 0, viewOffset: 0, selectedNodeId: nodes[0].id),
            for: workspaceId
        )

        controller.layoutRefreshController.resetState()
        let blocker = try LayoutRefreshTestSupport.block(controller, in: workspaceId, reason: .workspaceTransition)
        defer { LayoutRefreshTestSupport.unblock(controller, blocker: blocker) }

        XCTAssertTrue(controller.windowActionHandler.navigateToWindowInternal(
            token: nodes[3].token,
            workspaceId: workspaceId
        ))

        let state = manager.niriViewportState(for: workspaceId)
        XCTAssertEqual(state.selectedNodeId, nodes[3].id)
        XCTAssertTrue(manager.animationDriver.hasMotion(in: workspaceId))
    }

    func testCrossMonitorFocusSyncsNiriSelectedNodeIdAndArmsBorderFade() async throws {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "NiriSeamlessMovementTests-CrossMonitor",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        defer { controller.layoutRefreshController.resetState() }
        controller.motionPolicy.animationsEnabled = true
        controller.motionPolicy.systemReducesMotion = false
        controller.settings.borders.enabled = true
        controller.settings.workspaces.focusBorderFadeIn = true
        let leftFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let rightFrame = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)
        let leftMonitor = Monitor(
            id: .init(displayId: 988_201), displayId: 988_201,
            frame: leftFrame, visibleFrame: leftFrame, hasNotch: false, name: "Left"
        )
        let rightMonitor = Monitor(
            id: .init(displayId: 988_202), displayId: 988_202,
            frame: rightFrame, visibleFrame: rightFrame, hasNotch: false, name: "Right"
        )
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(
                name: "1", monitorAssignment: .specificDisplay(OutputId(from: leftMonitor)), layoutType: .niri
            ),
            WorkspaceConfiguration(
                name: "2", monitorAssignment: .specificDisplay(OutputId(from: rightMonitor)), layoutType: .niri
            )
        ]
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([leftMonitor, rightMonitor])
        manager.applySettings()
        let leftWs = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let rightWs = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        _ = manager.setActiveWorkspace(leftWs, on: leftMonitor.id)
        _ = manager.setActiveWorkspace(rightWs, on: rightMonitor.id)
        _ = manager.setInteractionMonitor(leftMonitor.id)
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)

        let leftToken = WindowToken(pid: 988_211, windowId: 988_221)
        let rightFirst = WindowToken(pid: 988_212, windowId: 988_222)
        let rightSecond = WindowToken(pid: 988_213, windowId: 988_223)
        _ = WindowAdmissionTestSupport.track(leftToken, in: leftWs, controller: controller)
        _ = WindowAdmissionTestSupport.track(rightFirst, in: rightWs, controller: controller)
        _ = WindowAdmissionTestSupport.track(rightSecond, in: rightWs, controller: controller)
        var rightNodes: [NiriWindow] = []
        manager.withEngineMutationScope {
            _ = engine.addWindow(token: leftToken, to: leftWs, afterSelection: nil)
            let firstNode = engine.addWindow(token: rightFirst, to: rightWs, afterSelection: nil)
            let secondNode = engine.addWindow(token: rightSecond, to: rightWs, afterSelection: firstNode.id)
            rightNodes = [firstNode, secondNode]
        }
        manager.updateNiriViewportState(
            ViewportState(activeColumnIndex: 0, viewOffset: 0, selectedNodeId: rightNodes[0].id),
            for: rightWs
        )
        _ = manager.rememberFocus(rightSecond, in: rightWs)
        _ = manager.setManagedFocus(leftToken, in: leftWs)
        let rightWindowFrame = CGRect(x: 1_500, y: 0, width: 500, height: 800)
        controller.axManager.confirmFrameWrite(for: rightSecond.windowId, frame: rightWindowFrame)
        controller.borderLiveBoundsProviderForTesting = { windowId in
            windowId == rightSecond.windowId ? rightWindowFrame : leftFrame
        }
        var createdPanel: BorderLayerPanel?
        let reconciler = installRecordingReconciler(on: controller, screenFrame: rightFrame) { createdPanel = $0 }
        defer {
            controller.hasStartedServices = false
            reconciler.cleanup()
        }
        controller.layoutRefreshController.layoutState.hasCompletedInitialRefresh = true
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        XCTAssertTrue(controller.workspaceNavigationHandler.focusMonitorCyclic(
            previous: false,
            from: leftMonitor.id
        ))
        XCTAssertEqual(manager.niriViewportState(for: rightWs).selectedNodeId, rightNodes[1].id)

        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        XCTAssertEqual(manager.pendingFocusedToken, rightSecond)
        let requestId = try XCTUnwrap(controller.intentLedger.newestFocusIntentId())
        XCTAssertTrue(manager.confirmManagedFocus(
            rightSecond,
            in: rightWs,
            activateWorkspaceOnMonitor: false,
            requestId: requestId
        ))
        reconciler.noteBorderChanged()
        reconciler.reconcileNow()
        XCTAssertEqual(reconciler.appliedScene.border?.token, rightSecond)
        XCTAssertNotNil(createdPanel?.gradientStrokeLayer.superlayer?.animationKeys()?.first)
    }

    func testMouseWheelVerticalFallbackAdvancesColumnsWithoutShift() throws {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "NiriSeamlessMovementTests-MouseWheel",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        defer { controller.layoutRefreshController.resetState() }
        controller.motionPolicy.animationsEnabled = false
        controller.settings.gestures.scrollEnabled = true
        let frame = CGRect(x: 0, y: 0, width: 1_200, height: 800)
        let monitor = Monitor(
            id: .init(displayId: 988_301), displayId: 988_301,
            frame: frame, visibleFrame: frame, hasNotch: false, name: "Wheel"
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
            let token = WindowToken(pid: pid_t(988_311 + index), windowId: 988_321 + index)
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
            manager.withEngineMutationScope {
                nodes.append(engine.addWindow(token: token, to: workspaceId, afterSelection: nodes.last?.id))
            }
        }
        manager.updateNiriViewportState(
            ViewportState(activeColumnIndex: 0, viewOffset: 0, selectedNodeId: nodes[0].id),
            for: workspaceId
        )

        let requiredFlags = controller.settings.gestures.scrollModifierKey.cgEventFlag
        XCTAssertEqual(
            MouseEventHandler.resolvedMouseWheelColumnDelta(deltaX: 0, deltaY: niriWheelScrollTickAmount),
            .init(axis: .vertical, value: niriWheelScrollTickAmount)
        )
        controller.mouseEventHandler.handleScrollWheelFromTap(MouseScrollIntake(
            location: CGPoint(x: 600, y: 400),
            deltaX: 0,
            deltaY: niriWheelScrollTickAmount,
            momentumPhase: 0,
            phase: 0,
            modifiersRawValue: requiredFlags.rawValue,
            isContinuous: false
        ))

        XCTAssertEqual(manager.niriViewportState(for: workspaceId).selectedNodeId, nodes[1].id)
        XCTAssertEqual(manager.pendingFocusedToken, nodes[1].token)
    }

    func testMoveCompletionArmsFocusBorderFadeAfterFollowingWindowToDestination() async throws {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "NiriSeamlessMovementTests-MoveBorderFade",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        defer { controller.layoutRefreshController.resetState() }
        controller.motionPolicy.animationsEnabled = true
        controller.motionPolicy.systemReducesMotion = false
        controller.settings.borders.enabled = true
        controller.settings.workspaces.focusBorderFadeIn = true
        controller.settings.focus.followsWindowToMonitor = true
        let frame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let monitor = Monitor(
            id: .init(displayId: 988_401), displayId: 988_401,
            frame: frame, visibleFrame: frame, hasNotch: false, name: "MoveFade"
        )
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(
                name: "1", monitorAssignment: .specificDisplay(OutputId(from: monitor)), layoutType: .niri
            ),
            WorkspaceConfiguration(
                name: "2", monitorAssignment: .specificDisplay(OutputId(from: monitor)), layoutType: .niri
            )
        ]
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        manager.applySettings()
        let ws1 = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        _ = manager.setActiveWorkspace(ws1, on: monitor.id)
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)
        let token = WindowToken(pid: 988_411, windowId: 988_421)
        _ = WindowAdmissionTestSupport.track(token, in: ws1, controller: controller)
        manager.withEngineMutationScope {
            _ = engine.addWindow(token: token, to: ws1, afterSelection: nil)
        }
        XCTAssertTrue(manager.setManagedFocus(token, in: ws1))
        controller.axManager.confirmFrameWrite(for: token.windowId, frame: frame)
        controller.borderLiveBoundsProviderForTesting = { _ in frame }
        var createdPanel: BorderLayerPanel?
        let reconciler = installRecordingReconciler(on: controller, screenFrame: frame) { createdPanel = $0 }
        defer {
            controller.hasStartedServices = false
            reconciler.cleanup()
        }
        controller.layoutRefreshController.layoutState.hasCompletedInitialRefresh = true
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        let outcome = controller.workspaceNavigationHandler.commitWindowMove(
            handle: WindowHandle(id: token),
            toWorkspaceId: ws2
        )
        guard case .changed = outcome else {
            XCTFail("Expected move to succeed")
            return
        }
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        XCTAssertEqual(controller.activeWorkspace()?.id, ws2)
        XCTAssertEqual(manager.pendingFocusedToken, token)
        let requestId = try XCTUnwrap(controller.intentLedger.newestFocusIntentId())
        XCTAssertTrue(manager.confirmManagedFocus(
            token,
            in: ws2,
            activateWorkspaceOnMonitor: false,
            requestId: requestId
        ))
        reconciler.noteBorderChanged()
        reconciler.reconcileNow()
        XCTAssertEqual(reconciler.appliedScene.border?.token, token)
        XCTAssertNotNil(createdPanel?.gradientStrokeLayer.superlayer?.animationKeys()?.first)
    }
}
