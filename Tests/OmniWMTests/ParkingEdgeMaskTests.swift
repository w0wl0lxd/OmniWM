// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

final class ParkingEdgeMaskTests: XCTestCase {
    func testDerivesOnePointMasksFromVisibleFrame() throws {
        let visibleFrame = CGRect(x: -1900, y: -40, width: 1840, height: 1010)
        let monitor = makeMonitor(
            displayId: 91,
            frame: CGRect(x: -1920, y: -80, width: 1920, height: 1080),
            visibleFrame: visibleFrame
        )

        let masks = SurfaceDerivation.deriveParkingEdgeMasks(monitors: [monitor], spaceTopology: .init())
        let left = try XCTUnwrap(masks.first { $0.key.side == .left })
        let right = try XCTUnwrap(masks.first { $0.key.side == .right })

        XCTAssertEqual(masks.count, 2)
        XCTAssertEqual(left.key.monitorId, monitor.id)
        XCTAssertEqual(left.frame, CGRect(x: -1900, y: -40, width: 1, height: 1010))
        XCTAssertEqual(right.key.monitorId, monitor.id)
        XCTAssertEqual(right.frame, CGRect(x: -61, y: -40, width: 1, height: 1010))
    }

    func testDerivesBothEdgesForEveryMonitor() {
        let first = makeMonitor(
            displayId: 92,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let second = makeMonitor(
            displayId: 93,
            frame: CGRect(x: 1440, y: 100, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1440, y: 100, width: 2560, height: 1415)
        )

        let masks = SurfaceDerivation.deriveParkingEdgeMasks(monitors: [first, second], spaceTopology: .init())

        XCTAssertEqual(masks.count, 4)
        XCTAssertEqual(
            Set(masks.map(\.key)),
            Set([
                ParkingEdgeMaskKey(monitorId: first.id, side: .left),
                ParkingEdgeMaskKey(monitorId: first.id, side: .right),
                ParkingEdgeMaskKey(monitorId: second.id, side: .left),
                ParkingEdgeMaskKey(monitorId: second.id, side: .right)
            ])
        )
    }

    func testSkipsDegenerateVisibleFrames() {
        let monitor = makeMonitor(
            displayId: 94,
            frame: CGRect(x: 0, y: 0, width: 100, height: 100),
            visibleFrame: CGRect(x: 0, y: 0, width: 1, height: 100)
        )

        XCTAssertTrue(SurfaceDerivation.deriveParkingEdgeMasks(monitors: [monitor], spaceTopology: .init()).isEmpty)
    }

    func testNativeFullscreenSuppressesOnlyItsDisplayAndDesktopRestoresGeometry() {
        let first = makeMonitor(
            displayId: 96,
            frame: CGRect(x: 0, y: 0, width: 3840, height: 2160),
            visibleFrame: CGRect(x: 55, y: 0, width: 3785, height: 2130)
        )
        let second = makeMonitor(
            displayId: 97,
            frame: CGRect(x: 3840, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 3840, y: 0, width: 1440, height: 875)
        )
        var topology = makeTopology(first: first, second: second, firstIsFullscreen: true)

        let fullscreenMasks = SurfaceDerivation.deriveParkingEdgeMasks(
            monitors: [first, second],
            spaceTopology: topology
        )

        XCTAssertEqual(fullscreenMasks, [
            DesiredParkingEdgeMask(
                key: ParkingEdgeMaskKey(monitorId: second.id, side: .left),
                frame: CGRect(x: 3840, y: 0, width: 1, height: 875)
            ),
            DesiredParkingEdgeMask(
                key: ParkingEdgeMaskKey(monitorId: second.id, side: .right),
                frame: CGRect(x: 5279, y: 0, width: 1, height: 875)
            )
        ])

        topology.displays[0].currentSpaceId = 1
        let desktopMasks = SurfaceDerivation.deriveParkingEdgeMasks(
            monitors: [first, second],
            spaceTopology: topology
        )

        XCTAssertEqual(desktopMasks, [
            DesiredParkingEdgeMask(
                key: ParkingEdgeMaskKey(monitorId: first.id, side: .left),
                frame: CGRect(x: 55, y: 0, width: 1, height: 2130)
            ),
            DesiredParkingEdgeMask(
                key: ParkingEdgeMaskKey(monitorId: first.id, side: .right),
                frame: CGRect(x: 3839, y: 0, width: 1, height: 2130)
            )
        ] + fullscreenMasks)
    }

    func testUnknownDisplayTopologyKeepsMasks() {
        let monitor = makeMonitor(
            displayId: 98,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let topology = SpaceTopology(
            displays: [.init(displayIdentifier: "other-display", spaceIds: [1], currentSpaceId: 1)],
            activeSpaceId: 1,
            fullscreenSpaceIds: [1]
        )

        let masks = SurfaceDerivation.deriveParkingEdgeMasks(monitors: [monitor], spaceTopology: topology)

        XCTAssertEqual(masks.count, 2)
        XCTAssertTrue(masks.allSatisfy { $0.key.monitorId == monitor.id })
    }

    @MainActor
    func testFullSceneRemovesAndRestoresMasksAfterActiveSpaceChanges() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "ParkingEdgeMaskTests")
        controller.settings.workspaceBar.enabled = false
        let first = makeMonitor(
            displayId: 95_002,
            frame: CGRect(x: 91_000, y: 92_000, width: 1440, height: 900),
            visibleFrame: CGRect(x: 91_055, y: 92_000, width: 1385, height: 875)
        )
        let second = makeMonitor(
            displayId: 95_003,
            frame: CGRect(x: 93_000, y: 92_000, width: 1440, height: 900),
            visibleFrame: CGRect(x: 93_000, y: 92_000, width: 1440, height: 875)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([first, second])
        controller.hasStartedServices = true
        let reconciler = controller.surfaceReconciler
        defer {
            controller.hasStartedServices = false
            reconciler.cleanup()
        }
        controller.workspaceManager.commitSpaceTopology(
            makeTopology(first: first, second: second, firstIsFullscreen: false)
        )
        reconciler.noteWorldChanged()
        reconciler.reconcileNow()
        let desktopMasks = reconciler.appliedScene.parkingEdgeMasks
        XCTAssertEqual(desktopMasks.count, 4)
        let firstSurfaceId = "parking-edge-mask-95002-left"
        let secondSurfaceId = "parking-edge-mask-95003-left"
        let firstWindow = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == firstSurfaceId }?.window
        )
        let secondWindow = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == secondSurfaceId }?.window
        )

        controller.workspaceManager.commitSpaceTopology(
            makeTopology(first: first, second: second, firstIsFullscreen: true)
        )
        controller.workspaceManager.recordReconcileEvent(.activeSpaceChanged(source: .service))
        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
        reconciler.reconcileNow()

        XCTAssertEqual(reconciler.appliedScene.parkingEdgeMasks, desktopMasks.filter { $0.key.monitorId == second.id })
        XCTAssertFalse(firstWindow.isVisible)
        XCTAssertFalse(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(firstSurfaceId))
        XCTAssertTrue(
            secondWindow === SurfaceCoordinator.shared.visibleSurfaceInfos()
                .first { $0.id == secondSurfaceId }?.window
        )

        controller.workspaceManager.commitSpaceTopology(
            makeTopology(first: first, second: second, firstIsFullscreen: false)
        )
        controller.workspaceManager.recordReconcileEvent(.activeSpaceChanged(source: .service))
        reconciler.reconcileNow()

        XCTAssertEqual(reconciler.appliedScene.parkingEdgeMasks, desktopMasks)
        let restoredSurface = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == firstSurfaceId }
        )
        XCTAssertEqual(restoredSurface.frame, CGRect(x: 91_055, y: 92_000, width: 1, height: 875))
        XCTAssertTrue(secondWindow.isVisible)
    }

    @MainActor
    func testManagerRegistersReusesAndRemovesInputBlockingMask() throws {
        let manager = ParkingEdgeMaskManager()
        let key = ParkingEdgeMaskKey(
            monitorId: Monitor.ID(displayId: 95_001),
            side: .left
        )
        let surfaceId = "parking-edge-mask-\(key.monitorId.displayId)-\(key.side.rawValue)"
        let firstFrame = CGRect(x: 91_000, y: 92_000, width: 1, height: 700)
        let secondFrame = CGRect(x: 91_100, y: 92_100, width: 1, height: 800)

        manager.apply([DesiredParkingEdgeMask(key: key, frame: firstFrame)])

        let firstInfo = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == surfaceId }
        )
        let firstWindow = try XCTUnwrap(firstInfo.window)
        XCTAssertEqual(firstInfo.kind, .parkingEdgeMask)
        XCTAssertEqual(firstInfo.hitTestPolicy, .interactive)
        XCTAssertEqual(firstInfo.capturePolicy, .excluded)
        XCTAssertFalse(firstInfo.suppressesManagedFocusRecovery)
        XCTAssertEqual(firstInfo.frame, firstFrame)
        XCTAssertGreaterThan(firstWindow.level.rawValue, NSWindow.Level.floating.rawValue)
        XCTAssertLessThan(firstWindow.level.rawValue, Int(CGWindowLevelForKey(.dockWindow)))
        XCTAssertFalse(firstWindow.ignoresMouseEvents)

        manager.apply([DesiredParkingEdgeMask(key: key, frame: secondFrame)])

        let secondInfo = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == surfaceId }
        )
        XCTAssertTrue(firstWindow === secondInfo.window)
        XCTAssertEqual(secondInfo.frame, secondFrame)

        manager.apply([])

        XCTAssertFalse(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(surfaceId))
        manager.removeAll()
        XCTAssertFalse(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(surfaceId))
    }

    @MainActor
    func testSeeThroughMaskKeepsTheSameInputWindow() throws {
        let manager = ParkingEdgeMaskManager()
        defer { manager.removeAll() }
        let key = ParkingEdgeMaskKey(monitorId: Monitor.ID(displayId: 95_002), side: .right)
        let surfaceId = "parking-edge-mask-\(key.monitorId.displayId)-\(key.side.rawValue)"
        let frame = CGRect(x: 93_000, y: 94_000, width: 1, height: 700)
        func window() throws -> NSWindow {
            try XCTUnwrap(SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == surfaceId }?.window)
        }

        manager.apply([DesiredParkingEdgeMask(key: key, frame: frame, drawsMask: false)])
        let seeThrough = try window()
        XCTAssertFalse(seeThrough.isOpaque)
        XCTAssertEqual(seeThrough.backgroundColor, .clear)
        XCTAssertFalse(seeThrough.ignoresMouseEvents)

        manager.apply([DesiredParkingEdgeMask(key: key, frame: frame)])
        let masking = try window()
        XCTAssertTrue(masking === seeThrough)
        XCTAssertTrue(masking.isOpaque)
        XCTAssertEqual(masking.backgroundColor, .black)
    }

    func testKeepAliveReservationsDeriveCornerCapFramesAndTrimOpaqueBody() throws {
        let visibleFrame = CGRect(x: 100, y: 40, width: 1440, height: 860)
        let monitor = makeMonitor(
            displayId: 95_210,
            frame: CGRect(x: 100, y: 0, width: 1440, height: 900),
            visibleFrame: visibleFrame
        )
        let leftKey = ParkingEdgeMaskKey(monitorId: monitor.id, side: .left)
        let rightKey = ParkingEdgeMaskKey(monitorId: monitor.id, side: .right)

        let masks = SurfaceDerivation.deriveParkingEdgeMasks(
            monitors: [monitor],
            spaceTopology: .init(),
            keepAliveReservations: [
                leftKey: ParkingEdgeKeepAliveReservation(top: 1, bottom: 0),
                rightKey: ParkingEdgeKeepAliveReservation(top: 1, bottom: 1)
            ]
        )
        let left = try XCTUnwrap(masks.first { $0.key == leftKey })
        let right = try XCTUnwrap(masks.first { $0.key == rightKey })

        XCTAssertEqual(left.frame, CGRect(x: 100, y: 40, width: 1, height: 860))
        XCTAssertEqual(left.effectiveKeepAliveCapFrames, [CGRect(x: 100, y: 899, width: 1, height: 1)])
        XCTAssertEqual(left.opaqueBodyFrame, CGRect(x: 100, y: 40, width: 1, height: 859))

        XCTAssertEqual(right.frame, CGRect(x: 1539, y: 40, width: 1, height: 860))
        XCTAssertEqual(
            right.effectiveKeepAliveCapFrames,
            [
                CGRect(x: 1539, y: 899, width: 1, height: 1),
                CGRect(x: 1539, y: 40, width: 1, height: 1)
            ]
        )
        XCTAssertEqual(right.opaqueBodyFrame, CGRect(x: 1539, y: 41, width: 1, height: 858))

        var seeThrough = left
        seeThrough.drawsMask = false
        XCTAssertTrue(seeThrough.effectiveKeepAliveCapFrames.isEmpty)
        XCTAssertEqual(seeThrough.opaqueBodyFrame, left.frame)
    }

    @MainActor
    func testVerticalOrientationTopAndBottomMasksInsetHorizontallyForKeepAliveCorners() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "ParkingEdgeMaskVerticalKeepAlive")
        controller.settings.workspaceBar.enabled = false
        controller.hasStartedServices = true
        defer { controller.hasStartedServices = false }

        let monitor = makeMonitor(
            displayId: 95_220,
            frame: CGRect(x: 100, y: 0, width: 900, height: 1600),
            visibleFrame: CGRect(x: 100, y: 30, width: 900, height: 1540)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        XCTAssertEqual(controller.settings.monitors.effectiveOrientation(for: monitor), .vertical)

        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let workspaceTwo = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        controller.workspaceManager.assignWorkspaceToMonitor(workspaceOne, monitorId: monitor.id)
        controller.workspaceManager.assignWorkspaceToMonitor(workspaceTwo, monitorId: monitor.id)
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))
        _ = controller.workspaceManager.focusWorkspace(id: workspaceOne)
        controller.niriLayoutHandler.enableNiriLayout()

        let activeFirst = WindowToken(pid: 95_221, windowId: 95_321)
        let activeSecond = WindowToken(pid: 95_222, windowId: 95_322)
        _ = WindowAdmissionTestSupport.track(activeFirst, in: workspaceOne, controller: controller)
        _ = WindowAdmissionTestSupport.track(activeSecond, in: workspaceOne, controller: controller)
        let engine = try XCTUnwrap(controller.niriEngine)
        controller.workspaceManager.withEngineMutationScope(in: workspaceOne) {
            _ = engine.syncWindows([activeFirst, activeSecond], in: workspaceOne, selectedNodeId: nil)
        }
        XCTAssertTrue(engine.hasProjectedColumns(in: workspaceOne))

        let topKey = ParkingEdgeMaskKey(monitorId: monitor.id, side: .top)
        let bottomKey = ParkingEdgeMaskKey(monitorId: monitor.id, side: .bottom)
        let leftKey = ParkingEdgeMaskKey(monitorId: monitor.id, side: .left)
        let rightKey = ParkingEdgeMaskKey(monitorId: monitor.id, side: .right)

        let baselineMasks = WorldView(controller: controller).parkingEdgeMasks()
        XCTAssertEqual(
            baselineMasks.first { $0.key == topKey }?.frame,
            CGRect(x: 100, y: 1569, width: 900, height: 1)
        )
        XCTAssertEqual(
            baselineMasks.first { $0.key == bottomKey }?.frame,
            CGRect(x: 100, y: 30, width: 900, height: 1)
        )

        let exemptEffects = ManagedWindowRuleEffects(exemptFromParkingOcclusion: true)
        let sampleFrame = CGRect(x: 140, y: 200, width: 500, height: 400)
        var liveFrames: [WindowToken: CGRect] = [:]
        controller.layoutRefreshController.fastFrameProvider = { token, _ in liveFrames[token] }

        func parkExemptWindow(_ token: WindowToken) throws {
            liveFrames[token] = sampleFrame
            _ = controller.workspaceManager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: workspaceTwo,
                ruleEffects: exemptEffects
            )
            let entry = try XCTUnwrap(controller.workspaceManager.entry(for: token))
            XCTAssertTrue(
                controller.layoutRefreshController.hideWindow(
                    entry,
                    monitor: monitor,
                    side: .right,
                    reason: .workspaceInactive,
                    observedFrame: sampleFrame
                )
            )
            liveFrames[token] = controller.axManager.parkTargetFrame(for: token.windowId)
        }

        // 1. Right top corner occupied -> .top insets 1pt from right, .bottom unchanged.
        try parkExemptWindow(WindowToken(pid: 95_231, windowId: 95_331))
        let oneExemptMasks = WorldView(controller: controller).parkingEdgeMasks()
        XCTAssertEqual(
            oneExemptMasks.first { $0.key == topKey }?.frame,
            CGRect(x: 100, y: 1569, width: 899, height: 1)
        )
        XCTAssertEqual(
            oneExemptMasks.first { $0.key == bottomKey }?.frame,
            CGRect(x: 100, y: 30, width: 900, height: 1)
        )

        // 2. Left top corner also occupied -> .top insets 1pt on both sides.
        try parkExemptWindow(WindowToken(pid: 95_232, windowId: 95_332))
        let twoExemptMasks = WorldView(controller: controller).parkingEdgeMasks()
        XCTAssertEqual(
            twoExemptMasks.first { $0.key == topKey }?.frame,
            CGRect(x: 101, y: 1569, width: 898, height: 1)
        )
        XCTAssertEqual(
            twoExemptMasks.first { $0.key == bottomKey }?.frame,
            CGRect(x: 100, y: 30, width: 900, height: 1)
        )

        // 3. Right bottom and left bottom corners occupied -> .bottom insets 1pt from right, then both sides.
        try parkExemptWindow(WindowToken(pid: 95_233, windowId: 95_333))
        let threeExemptMasks = WorldView(controller: controller).parkingEdgeMasks()
        XCTAssertEqual(
            threeExemptMasks.first { $0.key == bottomKey }?.frame,
            CGRect(x: 100, y: 30, width: 899, height: 1)
        )

        try parkExemptWindow(WindowToken(pid: 95_234, windowId: 95_334))
        for navigationEnabled in [true, false] {
            controller.settings.focus.edgeNavigationEnabled = navigationEnabled
            let fourExemptMasks = WorldView(controller: controller).parkingEdgeMasks()
            let topMask = try XCTUnwrap(fourExemptMasks.first { $0.key == topKey })
            let bottomMask = try XCTUnwrap(fourExemptMasks.first { $0.key == bottomKey })
            let leftMask = try XCTUnwrap(fourExemptMasks.first { $0.key == leftKey })
            let rightMask = try XCTUnwrap(fourExemptMasks.first { $0.key == rightKey })

            XCTAssertEqual(topMask.frame, CGRect(x: 101, y: 1569, width: 898, height: 1))
            XCTAssertEqual(bottomMask.frame, CGRect(x: 101, y: 30, width: 898, height: 1))
            for cap in leftMask.effectiveKeepAliveCapFrames + rightMask.effectiveKeepAliveCapFrames {
                XCTAssertFalse(topMask.frame.intersects(cap))
                XCTAssertFalse(bottomMask.frame.intersects(cap))
            }
        }
    }

    @MainActor
    func testKeepAliveCornerSlotTrimsOpaqueMaskAndCoversOnlyCornerWithNonOpaqueCap() throws {
        let manager = ParkingEdgeMaskManager()
        defer { manager.removeAll() }
        let key = ParkingEdgeMaskKey(monitorId: Monitor.ID(displayId: 95_211), side: .right)
        let maskSurfaceId = "parking-edge-mask-\(key.monitorId.displayId)-\(key.side.rawValue)"
        let topCapSurfaceId = "parking-edge-cap-\(key.monitorId.displayId)-\(key.side.rawValue)-0"
        let bottomCapSurfaceId = "parking-edge-cap-\(key.monitorId.displayId)-\(key.side.rawValue)-1"
        let edgeFrame = CGRect(x: 93_000, y: 94_000, width: 1, height: 700)
        let topCorner = CGRect(x: 93_000, y: 94_699, width: 1, height: 1)
        let bottomCorner = CGRect(x: 93_000, y: 94_000, width: 1, height: 1)

        manager.apply([
            DesiredParkingEdgeMask(
                key: key,
                frame: edgeFrame,
                keepAliveCapFrames: [topCorner]
            )
        ])

        let maskInfo = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == maskSurfaceId }
        )
        let maskWindow = try XCTUnwrap(maskInfo.window)
        let topCapInfo = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == topCapSurfaceId }
        )
        let topCapWindow = try XCTUnwrap(topCapInfo.window)

        XCTAssertTrue(maskWindow.isOpaque)
        XCTAssertEqual(maskWindow.backgroundColor, .black)
        XCTAssertEqual(maskWindow.frame, CGRect(x: 93_000, y: 94_000, width: 1, height: 699))
        XCTAssertFalse(maskWindow.frame.intersects(topCorner))
        XCTAssertEqual(maskInfo.capturePolicy, .excluded)

        XCTAssertFalse(topCapWindow.isOpaque)
        XCTAssertEqual(topCapWindow.backgroundColor.alphaComponent, 0.996, accuracy: 0.0001)
        XCTAssertEqual(topCapWindow.frame, topCorner)
        XCTAssertEqual(topCapWindow.level, ParkingEdgeMaskWindow.windowLevel)
        XCTAssertFalse(topCapWindow.ignoresMouseEvents)
        XCTAssertEqual(topCapInfo.kind, .parkingEdgeMask)
        XCTAssertEqual(topCapInfo.hitTestPolicy, .interactive)
        XCTAssertEqual(topCapInfo.capturePolicy, .excluded)

        manager.apply([
            DesiredParkingEdgeMask(
                key: key,
                frame: edgeFrame,
                keepAliveCapFrames: [topCorner, bottomCorner]
            )
        ])

        let bottomCapInfo = try XCTUnwrap(
            SurfaceCoordinator.shared.visibleSurfaceInfos().first { $0.id == bottomCapSurfaceId }
        )
        let bottomCapWindow = try XCTUnwrap(bottomCapInfo.window)
        XCTAssertEqual(maskWindow.frame, CGRect(x: 93_000, y: 94_001, width: 1, height: 698))
        XCTAssertFalse(maskWindow.frame.intersects(topCorner))
        XCTAssertFalse(maskWindow.frame.intersects(bottomCorner))
        XCTAssertFalse(bottomCapWindow.isOpaque)
        XCTAssertEqual(bottomCapWindow.backgroundColor.alphaComponent, 0.996, accuracy: 0.0001)
        XCTAssertEqual(bottomCapWindow.frame, bottomCorner)

        manager.apply([DesiredParkingEdgeMask(key: key, frame: edgeFrame)])
        XCTAssertEqual(maskWindow.frame, edgeFrame)
        XCTAssertTrue(maskWindow.isOpaque)
        XCTAssertEqual(maskWindow.backgroundColor, .black)
        XCTAssertFalse(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(topCapSurfaceId))
        XCTAssertFalse(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(bottomCapSurfaceId))
    }

    @MainActor
    func testHidingAHiddenFinDoesNotOrderItOutAgain() {
        let key = ParkingEdgeMaskKey(monitorId: Monitor.ID(displayId: 95_004), side: .left)
        let fin = ParkingEdgeFinWindow(key: key, onHoverChange: {}, onActivate: {})
        defer { fin.destroy() }
        var orderOuts = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("NSWindowDidOrderOffScreenAndFinishAnimatingNotification"),
            object: fin,
            queue: nil
        ) { _ in MainActor.assumeIsolated { orderOuts += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }
        let dwellArmed = {
            fin.contentView?.layer?.sublayers?.contains { $0.animation(forKey: "parkingEdge.dwell") != nil } == true
        }

        fin.setProgress(duration: 1.5)
        XCTAssertTrue(dwellArmed())
        fin.hide()
        XCTAssertFalse(dwellArmed())
        XCTAssertEqual(orderOuts, 0)

        let mask = CGRect(x: 91_000, y: 92_000, width: 1, height: 800)
        fin.show(at: CGPoint(x: 91_000.5, y: 92_400), maskFrame: mask, animated: false)
        XCTAssertTrue(fin.isVisible)
        fin.hide()
        XCTAssertFalse(fin.isVisible)
        XCTAssertEqual(orderOuts, 1)
        fin.hide()
        XCTAssertEqual(orderOuts, 1)
    }

    func testDerivesSkipsNonFiniteAndNegativeVisibleFrames() {
        let invalidFrames: [CGRect] = [
            .null,
            .infinite,
            CGRect(x: CGFloat.nan, y: 0, width: 1440, height: 900),
            CGRect(x: 0, y: CGFloat.infinity, width: 1440, height: 900),
            CGRect(x: 0, y: 0, width: CGFloat.nan, height: 900),
            CGRect(x: 0, y: 0, width: -1440, height: 900),
            CGRect(x: 0, y: 0, width: 1440, height: -900)
        ]
        for (offset, visibleFrame) in invalidFrames.enumerated() {
            let monitor = makeMonitor(
                displayId: 95_100 + CGDirectDisplayID(offset),
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                visibleFrame: visibleFrame
            )
            XCTAssertTrue(
                SurfaceDerivation.deriveParkingEdgeMasks(monitors: [monitor], spaceTopology: .init()).isEmpty
            )
        }
    }

    @MainActor
    func testFinFrameRejectsNonFinitePointsAndNonPositiveMasks() {
        let validMask = CGRect(x: 0, y: 0, width: 1, height: 800)
        let validPoint = CGPoint(x: 0.5, y: 400)
        let invalidPoints: [CGPoint] = [
            CGPoint(x: CGFloat.nan, y: 400),
            CGPoint(x: 0.5, y: CGFloat.infinity),
            CGPoint(x: -CGFloat.infinity, y: 400)
        ]
        for point in invalidPoints {
            XCTAssertEqual(ParkingEdgeFinWindow.frame(at: point, maskFrame: validMask, side: .left), .zero)
        }

        let invalidMasks: [CGRect] = [
            .zero,
            .null,
            .infinite,
            CGRect(x: CGFloat.nan, y: 0, width: 1, height: 800),
            CGRect(x: 0, y: 0, width: -1, height: 800),
            CGRect(x: 0, y: 0, width: 1, height: -800)
        ]
        for mask in invalidMasks {
            XCTAssertEqual(ParkingEdgeFinWindow.frame(at: validPoint, maskFrame: mask, side: .left), .zero)
        }
    }

    @MainActor
    func testFinSetProgressIgnoresNonFiniteDurationAndDeinitUnregisters() {
        let key = ParkingEdgeMaskKey(monitorId: Monitor.ID(displayId: 95_120), side: .left)
        let surfaceId = "parking-edge-fin-\(key.monitorId.displayId)-\(key.side.rawValue)"
        let baselineDead = SurfaceCoordinator.shared.runtimeSnapshot().dead
        weak var weakFin: ParkingEdgeFinWindow?
        autoreleasepool {
            let fin = ParkingEdgeFinWindow(key: key, onHoverChange: {}, onActivate: {})
            weakFin = fin
            fin.show(
                at: CGPoint(x: 91_000.5, y: 92_400),
                maskFrame: CGRect(x: 91_000, y: 92_000, width: 1, height: 800),
                animated: false
            )
            fin.setProgress(duration: .nan)
            let hasAnimation = fin.contentView?.layer?.sublayers?.contains {
                $0.animation(forKey: "parkingEdge.dwell") != nil
            } == true
            XCTAssertFalse(hasAnimation)
            XCTAssertTrue(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(surfaceId))
            XCTAssertTrue(SurfaceCoordinator.shared.contains(window: fin))
            // Ordering out releases AppKit's on-screen window list retain so deinit can fire without destroy().
            fin.hide()
            XCTAssertTrue(SurfaceCoordinator.shared.contains(window: fin))
        }
        XCTAssertNil(weakFin)
        XCTAssertFalse(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(surfaceId))
        XCTAssertEqual(SurfaceCoordinator.shared.runtimeSnapshot().dead, baselineDead)
    }

    @MainActor
    func testMaskDeinitUnregistersAndRejectsNonFiniteFrame() {
        let key = ParkingEdgeMaskKey(monitorId: Monitor.ID(displayId: 95_121), side: .right)
        let surfaceId = "parking-edge-mask-\(key.monitorId.displayId)-\(key.side.rawValue)"
        let baselineDead = SurfaceCoordinator.shared.runtimeSnapshot().dead
        weak var weakMask: ParkingEdgeMaskWindow?
        autoreleasepool {
            let maskWindow = ParkingEdgeMaskWindow(
                key: key,
                pointerLocation: { .zero },
                sleep: { _ in },
                canInteract: { _ in true },
                animationsEnabled: { false },
                onActivate: { _ in true }
            )
            weakMask = maskWindow
            let validFrame = CGRect(x: 91_000, y: 92_000, width: 1, height: 700)
            maskWindow.apply(DesiredParkingEdgeMask(key: key, frame: validFrame))
            XCTAssertTrue(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(surfaceId))
            XCTAssertTrue(SurfaceCoordinator.shared.contains(window: maskWindow))

            maskWindow.apply(
                DesiredParkingEdgeMask(key: key, frame: CGRect(x: CGFloat.nan, y: 0, width: 1, height: 700))
            )
            XCTAssertFalse(maskWindow.isVisible)
            maskWindow.apply(DesiredParkingEdgeMask(key: key, frame: .infinite))
            XCTAssertFalse(maskWindow.isVisible)
            // Still registered in SurfaceCoordinator while hidden; deinit must unregister without destroy().
            XCTAssertTrue(SurfaceCoordinator.shared.contains(window: maskWindow))
        }
        XCTAssertNil(weakMask)
        XCTAssertFalse(SurfaceCoordinator.shared.visibleSurfaceIDs().contains(surfaceId))
        XCTAssertEqual(SurfaceCoordinator.shared.runtimeSnapshot().dead, baselineDead)
    }

    func testSurfacePanelGeometryBackingFrameGuardsNonFiniteAndNegativeFrames() {
        XCTAssertEqual(
            SurfacePanelGeometry.backingFrame(for: CGRect(x: 10.7, y: 20.3, width: 100.2, height: 50.8)),
            CGRect(x: 10, y: 20, width: 101, height: 51)
        )
        XCTAssertEqual(SurfacePanelGeometry.backingFrame(for: .null), .zero)
        XCTAssertEqual(SurfacePanelGeometry.backingFrame(for: .infinite), .zero)
        XCTAssertEqual(
            SurfacePanelGeometry.backingFrame(for: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)),
            .zero
        )
        XCTAssertEqual(
            SurfacePanelGeometry.backingFrame(for: CGRect(x: 0, y: 0, width: -10, height: 10)),
            .zero
        )
    }

    private func makeTopology(first: Monitor, second: Monitor, firstIsFullscreen: Bool) -> SpaceTopology {
        SpaceTopology(
            displays: [
                .init(
                    displayIdentifier: String(first.displayId),
                    spaceIds: [1, 2],
                    currentSpaceId: firstIsFullscreen ? 2 : 1
                ),
                .init(displayIdentifier: String(second.displayId), spaceIds: [3], currentSpaceId: 3)
            ],
            activeSpaceId: 3,
            fullscreenSpaceIds: [2]
        )
    }

    private func makeMonitor(
        displayId: CGDirectDisplayID,
        frame: CGRect,
        visibleFrame: CGRect
    ) -> Monitor {
        Monitor(
            id: Monitor.ID(displayId: displayId),
            displayId: displayId,
            frame: frame,
            visibleFrame: visibleFrame,
            hasNotch: false,
            name: "Display \(displayId)"
        )
    }
}
