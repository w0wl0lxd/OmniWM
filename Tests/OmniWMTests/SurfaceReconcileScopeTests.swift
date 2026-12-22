// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class SurfaceReconcileScopeTests: XCTestCase {
    private enum AuxiliaryApply: Equatable {
        case tabRails(count: Int, forceOrdering: Bool)
        case nativeFullscreenPlaceholders(count: Int, forceOrdering: Bool)
    }

    func testFullSceneWinsWhenCoalescedWithBorderOnly() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let reconciler = controller.surfaceReconciler

        reconciler.noteBorderChanged()
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        reconciler.noteWorldChanged()
        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
        reconciler.noteBorderChanged()
        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)

        reconciler.reconcileNow()

        XCTAssertNil(reconciler.pendingReconcileScope)
        XCTAssertFalse(reconciler.reconcileScheduled)
    }

    func testForcedBorderRestackReordersAppliedAuxiliarySurfaces() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        var applies: [AuxiliaryApply] = []
        let reconciler = SurfaceReconciler(
            controller: controller,
            applyTabRails: { _, infos, forceOrdering in
                applies.append(.tabRails(count: infos.count, forceOrdering: forceOrdering))
            },
            applyNativeFullscreenPlaceholders: { _, placeholders, forceOrdering in
                applies.append(
                    .nativeFullscreenPlaceholders(
                        count: placeholders.count,
                        forceOrdering: forceOrdering
                    )
                )
            }
        )

        reconciler.noteBorderChanged()
        reconciler.reconcileNow()

        XCTAssertTrue(applies.isEmpty)

        reconciler.noteRestackOccurred()
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        XCTAssertTrue(reconciler.forceOrderingOnNextReconcile)
        reconciler.reconcileNow()

        XCTAssertEqual(
            applies,
            [
                .tabRails(count: 0, forceOrdering: true),
                .nativeFullscreenPlaceholders(count: 0, forceOrdering: true)
            ]
        )
    }

    func testCoalescedFullSceneRestackPreservesAuxiliaryForceOrdering() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        var applies: [AuxiliaryApply] = []
        let reconciler = SurfaceReconciler(
            controller: controller,
            applyTabRails: { _, infos, forceOrdering in
                applies.append(.tabRails(count: infos.count, forceOrdering: forceOrdering))
            },
            applyNativeFullscreenPlaceholders: { _, placeholders, forceOrdering in
                applies.append(
                    .nativeFullscreenPlaceholders(
                        count: placeholders.count,
                        forceOrdering: forceOrdering
                    )
                )
            }
        )

        reconciler.noteRestackOccurred()
        reconciler.noteWorldChanged()
        reconciler.reconcileNow()

        XCTAssertEqual(
            applies,
            [
                .tabRails(count: 0, forceOrdering: true),
                .nativeFullscreenPlaceholders(count: 0, forceOrdering: true)
            ]
        )
    }

    func testDisplayScaleInvalidationSchedulesBorderOnly() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let reconciler = controller.surfaceReconciler

        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)

        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
    }

    func testDisabledBorderRemovesDisplayScaleObserver() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let reconciler = controller.surfaceReconciler
        controller.settings.borders.enabled = false
        controller.borderSettingsChanged()
        reconciler.reconcileNow()

        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)

        XCTAssertNil(reconciler.pendingReconcileScope)
    }

    func testAnimationTickDoesNotConsumePendingFullScenePass() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let reconciler = controller.surfaceReconciler
        reconciler.noteWorldChanged()

        reconciler.reconcileAnimationTick()

        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
        XCTAssertTrue(reconciler.reconcileScheduled)
    }

    func testExternalFocusProductionPathSchedulesBorderOnly() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")

        XCTAssertTrue(controller.workspaceManager.recordExternalFocus(pid: 812_001, windowId: 812_002))

        XCTAssertEqual(controller.surfaceReconciler.pendingReconcileScope, .borderOnly)
    }

    func testSuppressionAndSystemModalProductionPathsRemainBorderOnly() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let token = WindowToken(pid: 812_051, windowId: 812_052)
        _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        controller.surfaceReconciler.reconcileNow()

        controller.workspaceManager.suppressFocusBorder(for: token)

        XCTAssertEqual(controller.surfaceReconciler.pendingReconcileScope, .borderOnly)
        controller.surfaceReconciler.reconcileNow()

        controller.workspaceManager.setSystemModalFocus(token)

        XCTAssertEqual(controller.surfaceReconciler.pendingReconcileScope, .borderOnly)
    }

    func testFloatingGeometryProductionPathSchedulesBorderOnly() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let token = WindowToken(pid: 812_101, windowId: 812_102)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: token.pid,
            windowId: token.windowId,
            to: workspaceId,
            mode: .floating
        )
        controller.surfaceReconciler.reconcileNow()

        controller.workspaceManager.updateFloatingGeometry(
            frame: CGRect(x: 100, y: 120, width: 800, height: 600),
            for: token
        )

        XCTAssertEqual(controller.surfaceReconciler.pendingReconcileScope, .borderOnly)
    }

    private func startedController() -> WMController {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        controller.workspaceManager.applyMonitorConfigurationChange([
            Monitor(
                id: .init(displayId: 812_301),
                displayId: 812_301,
                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                hasNotch: false,
                name: "Scope"
            )
        ])
        controller.hasStartedServices = true
        addTeardownBlock { @MainActor in
            controller.hasStartedServices = false
            controller.surfaceReconciler.cleanup()
        }
        return controller
    }

    private func tiledWindows(
        count: Int,
        controller: WMController
    ) throws -> (workspaceId: WorkspaceDescriptor.ID, tokens: [WindowToken]) {
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)
        let tokens = (0 ..< count).map { WindowToken(pid: 812_201, windowId: 812_210 + $0) }
        for token in tokens {
            _ = controller.workspaceManager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: workspaceId
            )
            controller.workspaceManager.withEngineMutationScope {
                _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
            }
        }
        return (workspaceId, tokens)
    }

    private func hiddenState(_ reason: HiddenReason) -> HiddenState {
        HiddenState(proportionalPosition: .zero, referenceMonitorId: nil, reason: reason)
    }

    func testLayoutEdgeHideAndRestoreScheduleBorderOnly() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let token = try XCTUnwrap(tiledWindows(count: 1, controller: controller).tokens.first)
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()

        controller.workspaceManager.setHiddenState(hiddenState(.layoutTransient(.left)), for: token)
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        reconciler.reconcileNow()

        controller.workspaceManager.setHiddenState(nil, for: token)
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
    }

    func testHidesThatSurfacesReadScheduleFullScene() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let tokens = try tiledWindows(count: 3, controller: controller).tokens
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()

        controller.workspaceManager.setHiddenState(hiddenState(.workspaceInactive), for: tokens[0])
        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
        reconciler.reconcileNow()

        controller.workspaceManager.setHiddenState(hiddenState(.scratchpad), for: tokens[1])
        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
        reconciler.reconcileNow()

        XCTAssertTrue(controller.workspaceManager.setScratchpadMembership(tokens[2], to: 1))
        reconciler.reconcileNow()
        controller.workspaceManager.setHiddenState(hiddenState(.layoutTransient(.left)), for: tokens[2])
        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
    }

    func testLayoutEdgeHideSchedulesFullSceneForWindowEventSubscribers() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        let token = try XCTUnwrap(tiledWindows(count: 1, controller: controller).tokens.first)
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }
        controller.ipcApplicationBridge = bridge
        let stream = await bridge.stream(for: .windowsChanged)
        XCTAssertTrue(controller.hasWindowOrLayoutEventSubscribers)
        controller.surfaceReconciler.reconcileNow()

        controller.workspaceManager.setHiddenState(hiddenState(.layoutTransient(.left)), for: token)

        XCTAssertEqual(controller.surfaceReconciler.pendingReconcileScope, .fullScene)
        withExtendedLifetime(stream) {}
    }

    func testLayoutEdgeHideSchedulesFullSceneWhileTabRailsExist() throws {
        let controller = startedController()
        let (workspaceId, tokens) = try tiledWindows(count: 2, controller: controller)
        let engine = try XCTUnwrap(controller.niriEngine)
        controller.workspaceManager.withEngineMutationScope {
            let columns = engine.columns(in: workspaceId)
            let moved = columns[1].windowNodes[0]
            moved.detach()
            columns[1].remove()
            columns[0].appendChild(moved)
            columns[0].displayMode = .tabbed
            columns[0].setActiveTileIdx(0)
        }
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()
        XCTAssertFalse(reconciler.appliedScene.tabRails.isEmpty)

        controller.workspaceManager.setHiddenState(hiddenState(.layoutTransient(.left)), for: tokens[0])

        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
    }

    func testFocusLeaseChangeSchedulesBorderOnlyAndReappliesParkingMasks() throws {
        let controller = startedController()
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()
        XCTAssertFalse(reconciler.appliedScene.parkingEdgeMasks.isEmpty)
        let masks = SurfaceCoordinator.shared.visibleSurfaceInfos().compactMap { $0.window as? ParkingEdgeMaskWindow }
        XCTAssertFalse(masks.isEmpty)
        masks.forEach { $0.orderOut(nil) }

        controller.focusPolicyEngine.beginLease(owner: .nativeMenu, reason: "test")

        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        XCTAssertTrue(masks.allSatisfy(\.isVisible))
    }

    func testBorderColorChangeSchedulesOnlyOneBorderPass() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        controller.surfaceReconciler.reconcileNow()
        controller.settings.borders.color = SettingsColor(red: 1, green: 0, blue: 0, alpha: 1)

        controller.borderSettingsChanged()

        XCTAssertEqual(controller.surfaceReconciler.pendingReconcileScope, .borderOnly)
        XCTAssertNil(controller.layoutRefreshController.layoutState.activeRefresh)
        XCTAssertNil(controller.layoutRefreshController.layoutState.pendingRefresh)
    }

    func testClearanceChangingBorderWidthSchedulesFullSceneAndLayout() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcileScopeTests")
        controller.settings.borders.enabled = true
        controller.settings.borders.width = 5
        controller.borderSettingsChanged()
        controller.surfaceReconciler.reconcileNow()
        controller.layoutRefreshController.layoutState.activeRefresh = nil
        controller.layoutRefreshController.layoutState.pendingRefresh = nil
        controller.settings.borders.width = 6

        controller.borderSettingsChanged()

        XCTAssertEqual(controller.surfaceReconciler.pendingReconcileScope, .fullScene)
        XCTAssertEqual(
            controller.layoutRefreshController.layoutState.activeRefresh?.reason
                ?? controller.layoutRefreshController.layoutState.pendingRefresh?.reason,
            .layoutConfigChanged
        )
    }

    func testBorderOnlyRestackPreservesAnimatedTabRailGeometry() throws {
        let controller = startedController()
        let (workspaceId, _) = try tiledWindows(count: 2, controller: controller)
        let engine = try XCTUnwrap(controller.niriEngine)
        let columnId: NodeId = controller.workspaceManager.withEngineMutationScope {
            let columns = engine.columns(in: workspaceId)
            let moved = columns[1].windowNodes[0]
            moved.detach()
            columns[1].remove()
            columns[0].appendChild(moved)
            columns[0].displayMode = .tabbed
            columns[0].setActiveTileIdx(0)
            columns[0].renderedFrame = CGRect(x: 100, y: 100, width: 500, height: 600)
            return columns[0].id
        }
        var appliedTabRails: [[TabRailInfo]] = []
        let reconciler = SurfaceReconciler(
            controller: controller,
            applyTabRails: { controller, infos, forceOrdering in
                appliedTabRails.append(infos)
                controller.tabRailManager.updateRails(
                    infos, forceOrdering: forceOrdering, style: controller.tabRailStyle
                )
            }
        )
        addTeardownBlock { @MainActor in
            reconciler.cleanup()
            controller.tabRailManager.removeAll()
        }
        reconciler.reconcileNow()
        let initialRail = try XCTUnwrap(reconciler.appliedScene.tabRails.first)
        XCTAssertEqual(initialRail.key, TabRailKey(workspaceId: workspaceId, owner: .niriColumn(columnId)))
        XCTAssertEqual(initialRail.tileFrame, CGRect(x: 100, y: 100, width: 500, height: 600))

        let animatedFrame = CGRect(x: 420, y: 100, width: 500, height: 600)
        let animatedDisplayFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        reconciler.applyAcceptedTabRailGeometry(
            [TabRailGeometryCommand(
                key: initialRail.key,
                tileFrame: animatedFrame,
                visibleTileFrame: animatedFrame,
                orderingWindowId: 999,
                displayFrame: animatedDisplayFrame
            )],
            workspaceId: workspaceId,
            displayId: 812_301
        )
        XCTAssertEqual(reconciler.appliedScene.tabRails.first?.tileFrame, animatedFrame)
        XCTAssertEqual(reconciler.appliedScene.tabRails.first?.visibleTileFrame, animatedFrame)
        XCTAssertEqual(reconciler.appliedScene.tabRails.first?.orderingWindowId, 999)
        XCTAssertEqual(reconciler.appliedScene.tabRails.first?.displayFrame, animatedDisplayFrame)

        appliedTabRails.removeAll()
        reconciler.noteRestackOccurred()
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        reconciler.reconcileNow()

        let restackedRail = try XCTUnwrap(appliedTabRails.last?.first)
        XCTAssertEqual(restackedRail.tileFrame, animatedFrame)
        XCTAssertEqual(restackedRail.visibleTileFrame, animatedFrame)
        XCTAssertEqual(restackedRail.orderingWindowId, 999)
        XCTAssertEqual(restackedRail.displayFrame, animatedDisplayFrame)
    }

    func testBorderOnlyRestackReordersMountedEdgePicturesBelowFocusTarget() throws {
        final class RecordingEdgePictureWindow: NiriEdgePictureWindow {
            var orderBackCount = 0
            var orderFrontCount = 0
            var windowServerOrders: [UInt32?] = []

            override func orderBack(_ sender: Any?) {
                orderBackCount += 1
                super.orderBack(sender)
            }

            override func orderFrontRegardless() {
                orderFrontCount += 1
                super.orderFrontRegardless()
            }

            override func orderInWindowServer(below target: UInt32?) {
                windowServerOrders.append(target)
            }

            override func moveInWindowServer(to _: CGRect) -> Bool {
                true
            }
        }

        let controller = startedController()
        let (workspaceId, tokens) = try tiledWindows(count: 2, controller: controller)
        let reconciler = SurfaceReconciler(controller: controller)
        let displayFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let pictureFrame = CGRect(x: 200, y: 700, width: 600, height: 600)
        let geometry = try XCTUnwrap(NiriEdgePictureGeometry(frame: pictureFrame, displayFrame: displayFrame))
        let panel = RecordingEdgePictureWindow()
        addTeardownBlock { @MainActor in
            reconciler.cleanup()
            controller.niriEdgePictures.reset()
            panel.destroy()
        }

        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let monitorSnapshot = LayoutMonitorSnapshot(
            monitorId: .init(displayId: 812_301), displayId: 812_301,
            frame: displayFrame, visibleFrame: displayFrame, workingFrame: displayFrame,
            fullscreenLayoutFrame: displayFrame, scale: 1, orientation: .vertical
        )
        let picture = NiriEdgePictures.Picture(workspaceId: workspaceId, monitor: monitorSnapshot, geometry: geometry)
        picture.content = .image(image)
        picture.surface = panel
        controller.niriEdgePictures.pictures[tokens[0]] = picture

        // Mounted with nil focus target: should order back (not front) with nil window-server target.
        panel.update(geometry: geometry, content: .image(image), activate: {})
        XCTAssertEqual(panel.orderBackCount, 1)
        XCTAssertEqual(panel.orderFrontCount, 0)
        XCTAssertEqual(panel.windowServerOrders, [nil])

        // Once focus changes and a border-only restack occurs, SurfaceReconciler must restack the mounted edge picture below the focused window.
        let monitorId = try XCTUnwrap(controller.workspaceManager.monitors.first?.id)
        XCTAssertTrue(controller.workspaceManager.confirmManagedFocus(
            tokens[1], in: workspaceId, onMonitor: monitorId, activateWorkspaceOnMonitor: true
        ))
        reconciler.noteRestackOccurred()
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        reconciler.reconcileNow()

        XCTAssertEqual(panel.windowServerOrders, [nil, UInt32(tokens[1].windowId)])

        // Repeating a forced border-only restack with the same focus target still forces another order pass.
        reconciler.noteRestackOccurred()
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        reconciler.reconcileNow()

        XCTAssertEqual(panel.windowServerOrders, [nil, UInt32(tokens[1].windowId), UInt32(tokens[1].windowId)])

        // Even when focus borders are disabled (so desiredBorder and appliedScene.border are both nil),
        // border-only focus invalidation must still update mounted edge picture ordering.
        controller.settings.borders.enabled = false
        reconciler.noteWorldChanged()
        reconciler.reconcileNow()
        XCTAssertNil(reconciler.appliedScene.border)

        XCTAssertTrue(controller.workspaceManager.confirmManagedFocus(
            tokens[0], in: workspaceId, onMonitor: monitorId, activateWorkspaceOnMonitor: true
        ))
        reconciler.noteBorderChanged()
        XCTAssertEqual(reconciler.pendingReconcileScope, .borderOnly)
        reconciler.reconcileNow()

        XCTAssertEqual(
            panel.windowServerOrders,
            [
                nil,
                UInt32(tokens[1].windowId),
                UInt32(tokens[1].windowId),
                UInt32(tokens[0].windowId)
            ]
        )
    }
}
