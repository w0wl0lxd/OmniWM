// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class KeepAliveParkingTests: XCTestCase {
    private static let exemptEffects = ManagedWindowRuleEffects(exemptFromParkingOcclusion: true)

    func testExemptCandidatesTakeCornerSlotsAndBalanceEdgesBeforeStacking() throws {
        let monitor = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 501),
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 850)
        )
        let firstToken = WindowToken(pid: 50_001, windowId: 50_101)
        let secondToken = WindowToken(pid: 50_002, windowId: 50_102)
        let thirdToken = WindowToken(pid: 50_003, windowId: 50_103)
        let size = CGSize(width: 800, height: 500)

        let plan = KeepAliveParkingPlan.resolve(
            candidates: [
                KeepAliveParkingCandidate(
                    token: firstToken,
                    admission: 1,
                    monitor: monitor,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 200,
                    size: size
                ),
                KeepAliveParkingCandidate(
                    token: secondToken,
                    admission: 2,
                    monitor: monitor,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 200,
                    size: size
                ),
                KeepAliveParkingCandidate(
                    token: thirdToken,
                    admission: 3,
                    monitor: monitor,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 200,
                    size: size
                )
            ],
            monitors: [monitor],
            baseReveal: 1
        )

        let first = try XCTUnwrap(plan.placementsByToken[firstToken])
        XCTAssertEqual(first.hostMonitorId, monitor.id)
        XCTAssertEqual(first.resolvedEdge, .maximum)
        XCTAssertEqual(first.origin, CGPoint(x: 1439, y: monitor.visibleFrame.maxY - size.height))

        let second = try XCTUnwrap(plan.placementsByToken[secondToken])
        XCTAssertEqual(second.hostMonitorId, monitor.id)
        XCTAssertEqual(second.resolvedEdge, .minimum)
        XCTAssertEqual(second.origin, CGPoint(x: -size.width + 1, y: monitor.visibleFrame.maxY - size.height))

        let third = try XCTUnwrap(plan.placementsByToken[thirdToken])
        XCTAssertEqual(third.hostMonitorId, monitor.id)
        XCTAssertEqual(third.resolvedEdge, .maximum)
        XCTAssertEqual(third.origin, CGPoint(x: 1439, y: monitor.visibleFrame.minY))

        XCTAssertEqual(
            plan.reservationsByEdge[ParkingEdgeReservationKey(monitorId: monitor.id, edge: .maximum)],
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 1)
        )
        XCTAssertEqual(
            plan.reservationsByEdge[ParkingEdgeReservationKey(monitorId: monitor.id, edge: .minimum)],
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )
        XCTAssertEqual(
            plan.monitorClearance(for: monitor.id),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 1)
        )
    }

    func testNonExemptParkedSiblingsClearActiveCornerSlotsAndDisplaceWhenExemptWindowParks() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "KeepAliveSiblingClearance")
        let monitor = Self.makeMonitor(
            displayId: 502,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 20, width: 1600, height: 950)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let workspaceTwo = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceTwo, on: monitor.id))

        let siblingEarly = WindowToken(pid: 51_001, windowId: 51_101)
        let exemptToken = WindowToken(pid: 51_002, windowId: 51_102)
        let siblingLate = WindowToken(pid: 51_003, windowId: 51_103)

        let earlyRef = WindowAdmissionTestSupport.axRef(for: siblingEarly)
        let exemptRef = WindowAdmissionTestSupport.axRef(for: exemptToken)
        let lateRef = WindowAdmissionTestSupport.axRef(for: siblingLate)

        _ = controller.workspaceManager.addWindow(
            earlyRef, pid: siblingEarly.pid, windowId: siblingEarly.windowId, to: workspaceOne
        )
        _ = controller.workspaceManager.addWindow(
            lateRef, pid: siblingLate.pid, windowId: siblingLate.windowId, to: workspaceOne
        )

        let topFlushFrame = CGRect(x: 200, y: monitor.visibleFrame.maxY - 400, width: 600, height: 400)
        let exemptInitialFrame = CGRect(x: 300, y: 250, width: 640, height: 420)
        var liveFrames: [WindowToken: CGRect] = [
            siblingEarly: topFlushFrame,
            siblingLate: topFlushFrame
        ]
        controller.layoutRefreshController.fastFrameProvider = { token, _ in liveFrames[token] }

        // 1. Park the non-exempt sibling flush with visibleFrame.maxY before any exempt window exists on workspaceOne.
        let earlyEntryBefore = try XCTUnwrap(controller.workspaceManager.entry(for: siblingEarly))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                earlyEntryBefore,
                monitor: monitor,
                side: .right,
                reason: .workspaceInactive,
                observedFrame: topFlushFrame
            )
        )
        let initialEarlyPark = try XCTUnwrap(controller.axManager.parkTargetFrame(for: siblingEarly.windowId))
        XCTAssertEqual(initialEarlyPark.origin, CGPoint(x: 1599, y: monitor.visibleFrame.maxY - 400))
        liveFrames[siblingEarly] = initialEarlyPark

        // 2. Admit and park the exempt window on the same edge: it claims the top 1pt corner slot and displaces siblingEarly.
        liveFrames[exemptToken] = exemptInitialFrame
        _ = controller.workspaceManager.addWindow(
            exemptRef,
            pid: exemptToken.pid,
            windowId: exemptToken.windowId,
            to: workspaceOne,
            ruleEffects: Self.exemptEffects
        )
        let exemptEntry = try XCTUnwrap(controller.workspaceManager.entry(for: exemptToken))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                exemptEntry,
                monitor: monitor,
                side: .right,
                reason: .workspaceInactive,
                observedFrame: exemptInitialFrame
            )
        )
        let exemptPark = try XCTUnwrap(controller.axManager.parkTargetFrame(for: exemptToken.windowId))
        XCTAssertEqual(
            exemptPark,
            CGRect(x: 1599, y: monitor.visibleFrame.maxY - 420, width: 640, height: 420)
        )

        let displacedEarlyPark = try XCTUnwrap(controller.axManager.parkTargetFrame(for: siblingEarly.windowId))
        XCTAssertEqual(displacedEarlyPark.origin.x, 1599)
        XCTAssertEqual(displacedEarlyPark.maxY, monitor.visibleFrame.maxY - 1)

        // 3. A non-exempt sibling parked afterward also respects the exact 1pt reserved top corner slot.
        let lateEntry = try XCTUnwrap(controller.workspaceManager.entry(for: siblingLate))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                lateEntry,
                monitor: monitor,
                side: .right,
                reason: .workspaceInactive,
                observedFrame: topFlushFrame
            )
        )
        let latePark = try XCTUnwrap(controller.axManager.parkTargetFrame(for: siblingLate.windowId))
        XCTAssertEqual(latePark.origin.x, 1599)
        XCTAssertEqual(latePark.maxY, monitor.visibleFrame.maxY - 1)
    }

    func testMultiMonitorTwoMonitorSharedSeamAndThreeMonitorMiddleRelocationKeyByResolvedHostAndEdge() throws {
        // Part A: 2-monitor shared seam. Left monitor's .maximum edge is shared with Right monitor.
        let twoLeft = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 510),
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let twoRight = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 511),
            frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1440, y: 0, width: 2560, height: 1415)
        )
        let seamFirst = WindowToken(pid: 52_001, windowId: 52_101)
        let seamSecond = WindowToken(pid: 52_002, windowId: 52_102)
        let seamSize = CGSize(width: 700, height: 500)

        let twoMonitorPlan = KeepAliveParkingPlan.resolve(
            candidates: [
                KeepAliveParkingCandidate(
                    token: seamFirst,
                    admission: 1,
                    monitor: twoLeft,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 200,
                    size: seamSize
                ),
                KeepAliveParkingCandidate(
                    token: seamSecond,
                    admission: 2,
                    monitor: twoLeft,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 200,
                    size: seamSize
                )
            ],
            monitors: [twoLeft, twoRight],
            baseReveal: 1
        )

        let seamFirstPlacement = try XCTUnwrap(twoMonitorPlan.placementsByToken[seamFirst])
        let seamSecondPlacement = try XCTUnwrap(twoMonitorPlan.placementsByToken[seamSecond])
        XCTAssertEqual(seamFirstPlacement.hostMonitorId, twoLeft.id)
        XCTAssertEqual(seamFirstPlacement.resolvedEdge, .minimum)
        XCTAssertEqual(seamFirstPlacement.origin, CGPoint(x: -seamSize.width + 1, y: 875 - seamSize.height))
        XCTAssertTrue(seamFirstPlacement.frame(for: seamSize).intersection(twoRight.frame).isNull)

        XCTAssertEqual(seamSecondPlacement.hostMonitorId, twoLeft.id)
        XCTAssertEqual(seamSecondPlacement.resolvedEdge, .minimum)
        XCTAssertEqual(seamSecondPlacement.origin, CGPoint(x: -seamSize.width + 1, y: 0))
        XCTAssertTrue(seamSecondPlacement.frame(for: seamSize).intersection(twoRight.frame).isNull)

        XCTAssertEqual(
            twoMonitorPlan.reservationsByEdge,
            [
                ParkingEdgeReservationKey(monitorId: twoLeft.id, edge: .minimum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 1)
            ]
        )
        XCTAssertEqual(twoMonitorPlan.monitorClearance(for: twoRight.id), .zero)

        // Part B: 3-monitor middle-monitor relocation. Middle monitor has no outer horizontal edges.
        let leftOuter = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 520),
            frame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 875)
        )
        let middle = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 521),
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let rightOuter = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 522),
            frame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 875)
        )
        let middleExempt = WindowToken(pid: 52_003, windowId: 52_103)
        let threeMonitors = [leftOuter, middle, rightOuter]

        let threeMonitorPlan = KeepAliveParkingPlan.resolve(
            candidates: [
                KeepAliveParkingCandidate(
                    token: middleExempt,
                    admission: 1,
                    monitor: middle,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 375,
                    size: seamSize
                )
            ],
            monitors: threeMonitors,
            baseReveal: 1
        )

        let relocated = try XCTUnwrap(threeMonitorPlan.placementsByToken[middleExempt])
        XCTAssertEqual(relocated.hostMonitorId, rightOuter.id)
        XCTAssertEqual(relocated.resolvedEdge, .maximum)
        XCTAssertEqual(relocated.origin, CGPoint(x: rightOuter.frame.maxX - 1, y: 875 - seamSize.height))
        XCTAssertTrue(relocated.frame(for: seamSize).intersection(middle.frame).isNull)
        XCTAssertTrue(relocated.frame(for: seamSize).intersection(leftOuter.frame).isNull)

        XCTAssertEqual(
            threeMonitorPlan.reservationsByEdge,
            [
                ParkingEdgeReservationKey(monitorId: rightOuter.id, edge: .maximum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
            ]
        )
        XCTAssertEqual(threeMonitorPlan.monitorClearance(for: middle.id), .zero)
        XCTAssertEqual(
            threeMonitorPlan.monitorClearance(for: rightOuter.id),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )
        XCTAssertEqual(
            threeMonitorPlan.maskReservations(),
            [
                ParkingEdgeMaskKey(monitorId: rightOuter.id, side: .right):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
            ]
        )

        // Non-exempt sibling relocating from middle monitor to rightOuter.maximum also clears the exact 1pt top corner slot.
        let siblingPlacement = HiddenWindowPlacementResolver(
            monitor: middle,
            monitors: threeMonitors,
            keepAliveReservations: threeMonitorPlan.reservationsByEdge
        ).placement(
            for: seamSize,
            requestedEdge: .maximum,
            orthogonalOrigin: 875 - seamSize.height,
            baseReveal: 1,
            orientation: .horizontal
        )
        XCTAssertEqual(siblingPlacement.hostMonitorId, rightOuter.id)
        XCTAssertEqual(siblingPlacement.resolvedEdge, .maximum)
        XCTAssertEqual(siblingPlacement.frame(for: seamSize).maxY, rightOuter.visibleFrame.maxY - 1)
    }

    func testThreeMonitorOuterEdgesBalanceAcrossLeftAndRightBeforeUsingBottomSlots() throws {
        let leftOuter = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 523),
            frame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 875)
        )
        let middle = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 524),
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let rightOuter = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 525),
            frame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 875)
        )
        let threeMonitors = [leftOuter, middle, rightOuter]
        let size = CGSize(width: 700, height: 500)
        let firstToken = WindowToken(pid: 52_201, windowId: 52_301)
        let secondToken = WindowToken(pid: 52_202, windowId: 52_302)
        let thirdToken = WindowToken(pid: 52_203, windowId: 52_303)

        let twoWindowPlan = KeepAliveParkingPlan.resolve(
            candidates: [
                KeepAliveParkingCandidate(
                    token: firstToken,
                    admission: 1,
                    monitor: middle,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 375,
                    size: size
                ),
                KeepAliveParkingCandidate(
                    token: secondToken,
                    admission: 2,
                    monitor: middle,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 375,
                    size: size
                )
            ],
            monitors: threeMonitors,
            baseReveal: 1
        )

        let firstPlacement = try XCTUnwrap(twoWindowPlan.placementsByToken[firstToken])
        XCTAssertEqual(firstPlacement.hostMonitorId, rightOuter.id)
        XCTAssertEqual(firstPlacement.resolvedEdge, .maximum)
        XCTAssertEqual(firstPlacement.origin, CGPoint(x: rightOuter.frame.maxX - 1, y: 875 - size.height))

        let secondPlacement = try XCTUnwrap(twoWindowPlan.placementsByToken[secondToken])
        XCTAssertEqual(secondPlacement.hostMonitorId, leftOuter.id)
        XCTAssertEqual(secondPlacement.resolvedEdge, .minimum)
        XCTAssertEqual(secondPlacement.origin, CGPoint(x: leftOuter.frame.minX - size.width + 1, y: 875 - size.height))

        XCTAssertEqual(
            twoWindowPlan.reservationsByEdge,
            [
                ParkingEdgeReservationKey(monitorId: rightOuter.id, edge: .maximum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 0),
                ParkingEdgeReservationKey(monitorId: leftOuter.id, edge: .minimum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
            ]
        )
        XCTAssertEqual(
            twoWindowPlan.monitorClearance(for: leftOuter.id),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )
        XCTAssertEqual(twoWindowPlan.monitorClearance(for: middle.id), .zero)
        XCTAssertEqual(
            twoWindowPlan.monitorClearance(for: rightOuter.id),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )

        let threeWindowPlan = KeepAliveParkingPlan.resolve(
            candidates: [
                KeepAliveParkingCandidate(
                    token: firstToken,
                    admission: 1,
                    monitor: middle,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 375,
                    size: size
                ),
                KeepAliveParkingCandidate(
                    token: secondToken,
                    admission: 2,
                    monitor: middle,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 375,
                    size: size
                ),
                KeepAliveParkingCandidate(
                    token: thirdToken,
                    admission: 3,
                    monitor: middle,
                    requestedEdge: .maximum,
                    preferredOrthogonalOrigin: 375,
                    size: size
                )
            ],
            monitors: threeMonitors,
            baseReveal: 1
        )

        let thirdPlacement = try XCTUnwrap(threeWindowPlan.placementsByToken[thirdToken])
        XCTAssertEqual(thirdPlacement.hostMonitorId, rightOuter.id)
        XCTAssertEqual(thirdPlacement.resolvedEdge, .maximum)
        XCTAssertEqual(thirdPlacement.origin, CGPoint(x: rightOuter.frame.maxX - 1, y: 0))
        XCTAssertEqual(
            threeWindowPlan.reservationsByEdge,
            [
                ParkingEdgeReservationKey(monitorId: rightOuter.id, edge: .maximum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 1),
                ParkingEdgeReservationKey(monitorId: leftOuter.id, edge: .minimum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
            ]
        )
    }

    func testClampedOrthogonalOriginExactBoundsAndOppositeEdgeFallback() {
        let monitor = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 526),
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 940)
        )
        let standardSize = CGSize(width: 600, height: 400)

        // 1. Exact top bound: maxY clamps to visibleFrame.maxY - 1 (969) and preserves already-clear interior origins.
        let topOnlyResolver = HiddenWindowPlacementResolver(
            monitor: monitor,
            monitors: [monitor],
            keepAliveReservations: [
                ParkingEdgeReservationKey(monitorId: monitor.id, edge: .maximum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
            ]
        )
        let clampedTop = topOnlyResolver.placement(
            for: standardSize,
            requestedEdge: .maximum,
            orthogonalOrigin: monitor.visibleFrame.maxY - standardSize.height,
            baseReveal: 1,
            orientation: .horizontal
        )
        XCTAssertEqual(clampedTop.resolvedEdge, .maximum)
        XCTAssertEqual(clampedTop.placementCost, 0)
        XCTAssertEqual(clampedTop.frame(for: standardSize).maxY, monitor.visibleFrame.maxY - 1)

        let alreadyClearTop = topOnlyResolver.placement(
            for: standardSize,
            requestedEdge: .maximum,
            orthogonalOrigin: monitor.visibleFrame.maxY - 1 - standardSize.height,
            baseReveal: 1,
            orientation: .horizontal
        )
        XCTAssertEqual(alreadyClearTop.origin, clampedTop.origin)

        // 2. Exact bottom bound: minY clamps to visibleFrame.minY + 1 (31).
        let bottomOnlyResolver = HiddenWindowPlacementResolver(
            monitor: monitor,
            monitors: [monitor],
            keepAliveReservations: [
                ParkingEdgeReservationKey(monitorId: monitor.id, edge: .maximum):
                    ParkingEdgeKeepAliveReservation(top: 0, bottom: 1)
            ]
        )
        let clampedBottom = bottomOnlyResolver.placement(
            for: standardSize,
            requestedEdge: .maximum,
            orthogonalOrigin: monitor.visibleFrame.minY,
            baseReveal: 1,
            orientation: .horizontal
        )
        XCTAssertEqual(clampedBottom.resolvedEdge, .maximum)
        XCTAssertEqual(clampedBottom.placementCost, 0)
        XCTAssertEqual(clampedBottom.origin.y, monitor.visibleFrame.minY + 1)

        // 3. Exact full interior span (height == visibleFrame.height - 2) fits cleanly on requestedEdge without fallback.
        let exactInteriorSize = CGSize(width: 600, height: monitor.visibleFrame.height - 2)
        let rightBothLeftTopResolver = HiddenWindowPlacementResolver(
            monitor: monitor,
            monitors: [monitor],
            keepAliveReservations: [
                ParkingEdgeReservationKey(monitorId: monitor.id, edge: .maximum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 1),
                ParkingEdgeReservationKey(monitorId: monitor.id, edge: .minimum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
            ]
        )
        let exactInteriorPlacement = rightBothLeftTopResolver.placement(
            for: exactInteriorSize,
            requestedEdge: .maximum,
            orthogonalOrigin: monitor.visibleFrame.minY,
            baseReveal: 1,
            orientation: .horizontal
        )
        XCTAssertEqual(exactInteriorPlacement.resolvedEdge, .maximum)
        XCTAssertEqual(exactInteriorPlacement.placementCost, 0)
        XCTAssertEqual(exactInteriorPlacement.origin.y, monitor.visibleFrame.minY + 1)
        XCTAssertEqual(exactInteriorPlacement.frame(for: exactInteriorSize).maxY, monitor.visibleFrame.maxY - 1)

        // 4. Oversize window (height > visibleFrame.height - 2) cannot clear both corners on .maximum, so it falls back to .minimum.
        let oversize = CGSize(width: 600, height: monitor.visibleFrame.height)
        let fallbackPlacement = rightBothLeftTopResolver.placement(
            for: oversize,
            requestedEdge: .maximum,
            orthogonalOrigin: monitor.visibleFrame.minY,
            baseReveal: 1,
            orientation: .horizontal
        )
        XCTAssertEqual(fallbackPlacement.resolvedEdge, .minimum)
        XCTAssertEqual(fallbackPlacement.placementCost, 0)
        XCTAssertEqual(
            fallbackPlacement.origin,
            CGPoint(x: -oversize.width + 1, y: monitor.visibleFrame.maxY - 1 - oversize.height)
        )
        XCTAssertEqual(fallbackPlacement.frame(for: oversize).maxY, monitor.visibleFrame.maxY - 1)

        // 5. When both edges reserve top and bottom, an oversize window preserves the top corner slot (maxY == visibleFrame.maxY - 1).
        let bothEdgesFullResolver = HiddenWindowPlacementResolver(
            monitor: monitor,
            monitors: [monitor],
            keepAliveReservations: [
                ParkingEdgeReservationKey(monitorId: monitor.id, edge: .maximum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 1),
                ParkingEdgeReservationKey(monitorId: monitor.id, edge: .minimum):
                    ParkingEdgeKeepAliveReservation(top: 1, bottom: 1)
            ]
        )
        let saturatedPlacement = bothEdgesFullResolver.placement(
            for: oversize,
            requestedEdge: .maximum,
            orthogonalOrigin: monitor.visibleFrame.minY,
            baseReveal: 1,
            orientation: .horizontal
        )
        XCTAssertEqual(saturatedPlacement.resolvedEdge, .maximum)
        XCTAssertEqual(saturatedPlacement.frame(for: oversize).maxY, monitor.visibleFrame.maxY - 1)
    }

    func testLayoutFramesReserveOnePointClearanceInWorkingAndUngappedFullscreenFrames() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "KeepAliveLayoutClearance")
        Self.disableLayoutChrome(on: controller)

        let monitor = Self.makeMonitor(
            displayId: 530,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 970)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let workspaceTwo = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceTwo, on: monitor.id))

        let baseline = controller.layoutFrames(for: monitor, scale: 2)
        XCTAssertEqual(baseline.workingFrame, monitor.visibleFrame)
        XCTAssertEqual(baseline.fullscreenLayoutFrame, monitor.visibleFrame)
        XCTAssertEqual(baseline.borderSafeFillFrame, monitor.visibleFrame)

        let firstExempt = WindowToken(pid: 53_001, windowId: 53_101)
        let secondExempt = WindowToken(pid: 53_002, windowId: 53_102)
        let thirdExempt = WindowToken(pid: 53_003, windowId: 53_103)
        let sampleFrame = CGRect(x: 100, y: 100, width: 700, height: 500)
        var liveFrames: [WindowToken: CGRect] = [firstExempt: sampleFrame]
        controller.layoutRefreshController.fastFrameProvider = { token, _ in liveFrames[token] }

        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: firstExempt),
            pid: firstExempt.pid,
            windowId: firstExempt.windowId,
            to: workspaceOne,
            ruleEffects: Self.exemptEffects
        )
        let firstEntry = try XCTUnwrap(controller.workspaceManager.entry(for: firstExempt))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                firstEntry, monitor: monitor, side: .right, reason: .workspaceInactive, observedFrame: sampleFrame
            )
        )

        let topReserved = controller.layoutFrames(for: monitor, scale: 2)
        XCTAssertEqual(topReserved.workingFrame, CGRect(x: 0, y: 0, width: 1600, height: 969))
        XCTAssertEqual(topReserved.fullscreenLayoutFrame, CGRect(x: 0, y: 0, width: 1600, height: 969))
        XCTAssertEqual(topReserved.borderSafeFillFrame, CGRect(x: 0, y: 0, width: 1600, height: 969))

        for token in [secondExempt, thirdExempt] {
            liveFrames[token] = sampleFrame
            _ = controller.workspaceManager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: workspaceOne,
                ruleEffects: Self.exemptEffects
            )
            let entry = try XCTUnwrap(controller.workspaceManager.entry(for: token))
            XCTAssertTrue(
                controller.layoutRefreshController.hideWindow(
                    entry, monitor: monitor, side: .right, reason: .workspaceInactive, observedFrame: sampleFrame
                )
            )
        }

        let bothReserved = controller.layoutFrames(for: monitor, scale: 2)
        XCTAssertEqual(bothReserved.workingFrame, CGRect(x: 0, y: 1, width: 1600, height: 968))
        XCTAssertEqual(bothReserved.fullscreenLayoutFrame, CGRect(x: 0, y: 1, width: 1600, height: 968))
        XCTAssertEqual(bothReserved.borderSafeFillFrame, CGRect(x: 0, y: 1, width: 1600, height: 968))

        // Fullscreen space on the display suppresses keep-alive layout clearance.
        controller.workspaceManager.commitSpaceTopology(
            SpaceTopology(
                displays: [.init(displayIdentifier: String(monitor.displayId), spaceIds: [1, 2], currentSpaceId: 2)],
                activeSpaceId: 2,
                fullscreenSpaceIds: [2]
            )
        )
        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)
    }

    func testSinglePassWorkspaceSwitchClearanceAppliesBeforeParkAndClearsBeforeUnpark() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "KeepAliveSinglePassWorkspaceSwitch")
        Self.disableLayoutChrome(on: controller)

        let monitor = Self.makeMonitor(
            displayId: 535,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 970)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let workspaceTwo = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))

        let exemptToken = WindowToken(pid: 53_501, windowId: 53_601)
        let visibleExemptFrame = CGRect(x: 120, y: 140, width: 700, height: 500)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: exemptToken),
            pid: exemptToken.pid,
            windowId: exemptToken.windowId,
            to: workspaceOne,
            mode: .floating,
            ruleEffects: Self.exemptEffects
        )
        controller.workspaceManager.updateFloatingGeometry(frame: visibleExemptFrame, for: exemptToken)
        var liveFrames: [WindowToken: CGRect] = [exemptToken: visibleExemptFrame]
        controller.layoutRefreshController.fastFrameProvider = { token, _ in liveFrames[token] }

        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame, monitor.visibleFrame)

        // 1. Switching away from workspaceOne reserves 1pt clearance immediately in a single pass before hideWindow runs.
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceTwo, on: monitor.id))
        XCTAssertNil(controller.workspaceManager.hiddenState(for: exemptToken))
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )
        let switchAwayFrames = controller.layoutFrames(for: monitor, scale: 2)
        XCTAssertEqual(switchAwayFrames.workingFrame, CGRect(x: 0, y: 0, width: 1600, height: 969))
        XCTAssertEqual(switchAwayFrames.fullscreenLayoutFrame, CGRect(x: 0, y: 0, width: 1600, height: 969))

        controller.layoutRefreshController.hideInactiveWorkspacesSync()
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: exemptToken)?.reason, .workspaceInactive)
        let parkedFrame = try XCTUnwrap(controller.axManager.parkTargetFrame(for: exemptToken.windowId))
        XCTAssertEqual(parkedFrame, CGRect(x: 1599, y: 470, width: 700, height: 500))
        liveFrames[exemptToken] = parkedFrame
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame, switchAwayFrames.workingFrame)

        // 2. Switching back to workspaceOne drops clearance immediately in a single pass before unhideWindow runs.
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: exemptToken)?.reason, .workspaceInactive)
        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)
        let switchBackFrames = controller.layoutFrames(for: monitor, scale: 2)
        XCTAssertEqual(switchBackFrames.workingFrame, monitor.visibleFrame)
        XCTAssertEqual(switchBackFrames.fullscreenLayoutFrame, monitor.visibleFrame)

        let parkedEntry = try XCTUnwrap(controller.workspaceManager.entry(for: exemptToken))
        XCTAssertTrue(controller.layoutRefreshController.unhideWindow(parkedEntry, monitor: monitor))
        XCTAssertNil(controller.workspaceManager.hiddenState(for: exemptToken))
        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)
    }

    func testUnparkRestoresFloatingAndTiledExemptWindowsAndClearsCapAndLayoutClearance() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "KeepAliveUnparkRestore")
        Self.disableLayoutChrome(on: controller)
        controller.hasStartedServices = true
        defer { controller.hasStartedServices = false }
        let createdTiledContext = try await AppAXContextRegistry.getOrCreate(.current, pid: 54_002)
        let tiledContext = try XCTUnwrap(createdTiledContext)
        defer { tiledContext.destroy() }

        let monitor = Self.makeMonitor(
            displayId: 540,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 970)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let workspaceTwo = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))

        // 1. Floating exempt window park + unpark restoration.
        let floatingToken = WindowToken(pid: 54_001, windowId: 54_101)
        let floatingInitialFrame = CGRect(x: 220, y: 180, width: 640, height: 420)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: floatingToken),
            pid: floatingToken.pid,
            windowId: floatingToken.windowId,
            to: workspaceOne,
            mode: .floating,
            ruleEffects: Self.exemptEffects
        )
        controller.workspaceManager.updateFloatingGeometry(frame: floatingInitialFrame, for: floatingToken)
        var liveFrames: [WindowToken: CGRect] = [floatingToken: floatingInitialFrame]
        controller.layoutRefreshController.fastFrameProvider = { token, _ in liveFrames[token] }

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceTwo, on: monitor.id))
        let floatingEntry = try XCTUnwrap(controller.workspaceManager.entry(for: floatingToken))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                floatingEntry,
                monitor: monitor,
                side: .right,
                reason: .workspaceInactive,
                observedFrame: floatingInitialFrame
            )
        )
        let floatingParked = try XCTUnwrap(controller.axManager.parkTargetFrame(for: floatingToken.windowId))
        XCTAssertEqual(floatingParked, CGRect(x: 1599, y: 550, width: 640, height: 420))
        liveFrames[floatingToken] = floatingParked
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )
        let parkedRightMask = try XCTUnwrap(
            WorldView(controller: controller).parkingEdgeMasks().first { $0.key.side == .right }
        )
        XCTAssertEqual(parkedRightMask.effectiveKeepAliveCapFrames, [CGRect(x: 1599, y: 969, width: 1, height: 1)])

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))
        let parkedFloatingEntry = try XCTUnwrap(controller.workspaceManager.entry(for: floatingToken))
        XCTAssertTrue(controller.layoutRefreshController.unhideWindow(parkedFloatingEntry, monitor: monitor))
        XCTAssertNil(controller.workspaceManager.hiddenState(for: floatingToken))
        XCTAssertEqual(
            controller.axManager.pendingFrameWrite(for: floatingToken.windowId)
                ?? controller.axManager.lastAppliedFrame(for: floatingToken.windowId)
                ?? controller.workspaceManager.resolvedFloatingFrame(for: floatingToken, preferredMonitor: monitor),
            floatingInitialFrame
        )
        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)
        XCTAssertTrue(
            WorldView(controller: controller).parkingEdgeMasks().allSatisfy(\.effectiveKeepAliveCapFrames.isEmpty)
        )

        // 2. Tiled exempt window park + unpark restoration via LayoutVisibilityApplication.
        let tiledToken = WindowToken(pid: 54_002, windowId: 54_102)
        let tiledFrame = CGRect(x: 0, y: 0, width: 1600, height: 970)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: tiledToken),
            pid: tiledToken.pid,
            windowId: tiledToken.windowId,
            to: workspaceOne,
            mode: .tiling,
            ruleEffects: Self.exemptEffects
        )
        liveFrames[tiledToken] = tiledFrame

        let snapshot = LayoutMonitorSnapshot(
            monitorId: monitor.id,
            displayId: monitor.displayId,
            frame: monitor.frame,
            visibleFrame: monitor.visibleFrame,
            workingFrame: monitor.visibleFrame,
            fullscreenLayoutFrame: monitor.visibleFrame,
            scale: 2,
            orientation: .horizontal
        )
        var hideApplication = LayoutVisibilityApplication(
            plan: WorkspaceLayoutPlan(
                workspaceId: workspaceOne,
                monitor: snapshot,
                sessionPatch: .init(workspaceId: workspaceOne, viewportState: nil),
                diff: WorkspaceLayoutDiff(visibilityChanges: [.hide(tiledToken, side: .left)])
            ),
            monitor: monitor,
            controller: controller,
            refreshController: controller.layoutRefreshController
        )
        hideApplication.execute()

        let tiledParked = try XCTUnwrap(controller.axManager.parkTargetFrame(for: tiledToken.windowId))
        XCTAssertEqual(tiledParked, CGRect(x: -1599, y: 0, width: 1600, height: 970))
        liveFrames[tiledToken] = tiledParked
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )

        var showApplication = LayoutVisibilityApplication(
            plan: WorkspaceLayoutPlan(
                workspaceId: workspaceOne,
                monitor: snapshot,
                sessionPatch: .init(workspaceId: workspaceOne, viewportState: nil),
                diff: WorkspaceLayoutDiff(
                    frameChanges: [.init(token: tiledToken, frame: tiledFrame, forceApply: false)],
                    visibilityChanges: [.show(tiledToken)]
                )
            ),
            monitor: monitor,
            controller: controller,
            refreshController: controller.layoutRefreshController
        )
        showApplication.execute()

        XCTAssertNil(controller.workspaceManager.hiddenState(for: tiledToken))
        XCTAssertEqual(controller.axManager.pendingFrameWrite(for: tiledToken.windowId), tiledFrame)
        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame, monitor.visibleFrame)
        XCTAssertTrue(
            WorldView(controller: controller).parkingEdgeMasks().allSatisfy(\.effectiveKeepAliveCapFrames.isEmpty)
        )
    }

    func testUnparkAndClosePromoteRemainingExemptWindowsIntoFreedTopCornerSlots() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "KeepAliveReslotOnUnparkAndClose")
        Self.disableLayoutChrome(on: controller)

        let monitor = Self.makeMonitor(
            displayId: 545,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 970)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))

        let first = WindowToken(pid: 54_501, windowId: 54_601)
        let second = WindowToken(pid: 54_502, windowId: 54_602)
        let third = WindowToken(pid: 54_503, windowId: 54_603)
        let fourth = WindowToken(pid: 54_504, windowId: 54_604)
        let sampleFrame = CGRect(x: 100, y: 100, width: 700, height: 500)
        var liveFrames: [WindowToken: CGRect] = [:]
        controller.layoutRefreshController.fastFrameProvider = { token, _ in liveFrames[token] }

        for token in [first, second, third] {
            liveFrames[token] = sampleFrame
            _ = controller.workspaceManager.addWindow(
                WindowAdmissionTestSupport.axRef(for: token),
                pid: token.pid,
                windowId: token.windowId,
                to: workspaceOne,
                mode: .tiling,
                ruleEffects: Self.exemptEffects
            )
            let entry = try XCTUnwrap(controller.workspaceManager.entry(for: token))
            XCTAssertTrue(
                controller.layoutRefreshController.hideWindow(
                    entry,
                    monitor: monitor,
                    side: .right,
                    reason: .layoutTransient,
                    observedFrame: sampleFrame
                )
            )
            liveFrames[token] = controller.axManager.parkTargetFrame(for: token.windowId)
        }

        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: first.windowId),
            CGRect(x: 1599, y: 470, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: second.windowId),
            CGRect(x: -699, y: 470, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: third.windowId),
            CGRect(x: 1599, y: 0, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 1)
        )

        // 1. Unparking `first` frees the right top corner; `second` re-slots to right top and `third` promotes out of bottom to left top.
        let snapshot = LayoutMonitorSnapshot(
            monitorId: monitor.id,
            displayId: monitor.displayId,
            frame: monitor.frame,
            visibleFrame: monitor.visibleFrame,
            workingFrame: monitor.visibleFrame,
            fullscreenLayoutFrame: monitor.visibleFrame,
            scale: 2,
            orientation: .horizontal
        )
        var showFirst = LayoutVisibilityApplication(
            plan: WorkspaceLayoutPlan(
                workspaceId: workspaceOne,
                monitor: snapshot,
                sessionPatch: .init(workspaceId: workspaceOne, viewportState: nil),
                diff: WorkspaceLayoutDiff(
                    frameChanges: [.init(token: first, frame: sampleFrame, forceApply: false)],
                    visibilityChanges: [.show(first)]
                )
            ),
            monitor: monitor,
            controller: controller,
            refreshController: controller.layoutRefreshController
        )
        showFirst.execute()
        liveFrames[first] = sampleFrame
        liveFrames[second] = controller.axManager.parkTargetFrame(for: second.windowId)
        liveFrames[third] = controller.axManager.parkTargetFrame(for: third.windowId)

        XCTAssertNil(controller.workspaceManager.hiddenState(for: first))
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: second.windowId),
            CGRect(x: 1599, y: 470, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: third.windowId),
            CGRect(x: -699, y: 470, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )

        // 2. Park `fourth` (occupying right bottom again), then close `second`: `third` and `fourth` promote into the two top corners.
        liveFrames[fourth] = sampleFrame
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: fourth),
            pid: fourth.pid,
            windowId: fourth.windowId,
            to: workspaceOne,
            mode: .tiling,
            ruleEffects: Self.exemptEffects
        )
        let fourthEntry = try XCTUnwrap(controller.workspaceManager.entry(for: fourth))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                fourthEntry,
                monitor: monitor,
                side: .right,
                reason: .layoutTransient,
                observedFrame: sampleFrame
            )
        )
        liveFrames[fourth] = controller.axManager.parkTargetFrame(for: fourth.windowId)
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: fourth.windowId),
            CGRect(x: 1599, y: 0, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 1)
        )

        _ = controller.workspaceManager.removeWindow(pid: second.pid, windowId: second.windowId)

        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: third.windowId),
            CGRect(x: 1599, y: 470, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: fourth.windowId),
            CGRect(x: -699, y: 470, width: 700, height: 500)
        )
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )
    }

    func testParkedScratchpadRuleChangeReconcilesCornerSlotAndLayoutClearance() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "KeepAliveScratchpadRuleChange")
        Self.disableLayoutChrome(on: controller)

        let monitor = Self.makeMonitor(
            displayId: 546,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 970)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))

        let slot = try XCTUnwrap(ScratchpadIndex(1))
        let scratchpadToken = WindowToken(pid: 54_701, windowId: 54_801)
        let peerExempt = WindowToken(pid: 54_702, windowId: 54_802)
        let initialFrame = CGRect(x: 200, y: 200, width: 640, height: 420)
        let peerFrame = CGRect(x: 150, y: 180, width: 600, height: 400)
        var liveFrames: [WindowToken: CGRect] = [scratchpadToken: initialFrame]
        controller.layoutRefreshController.fastFrameProvider = { token, _ in liveFrames[token] }

        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: scratchpadToken),
            pid: scratchpadToken.pid,
            windowId: scratchpadToken.windowId,
            to: workspaceOne,
            mode: .floating
        )
        controller.workspaceManager.updateFloatingGeometry(frame: initialFrame, for: scratchpadToken)
        XCTAssertTrue(controller.ensureScratchpadMembership(scratchpadToken, in: slot, observedFrame: initialFrame))
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: scratchpadToken)?.reason, .scratchpad)
        let initialScratchpadPark = try XCTUnwrap(controller.axManager.parkTargetFrame(for: scratchpadToken.windowId))
        XCTAssertEqual(initialScratchpadPark, CGRect(x: 1599, y: 200, width: 640, height: 420))
        liveFrames[scratchpadToken] = initialScratchpadPark
        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)

        let facts = WindowRuleFacts(
            appName: "Discord",
            ax: AXWindowFacts(
                role: kAXWindowRole as String,
                subrole: kAXStandardWindowSubrole as String,
                title: "Discord",
                hasCloseButton: true,
                hasFullscreenButton: true,
                fullscreenButtonEnabled: true,
                hasZoomButton: true,
                hasMinimizeButton: true,
                appPolicy: .regular,
                bundleId: "com.hnc.Discord",
                attributeFetchSucceeded: true
            ),
            sizeConstraints: .unconstrained,
            windowServer: nil
        )
        controller.axEventHandler.windowInfoBatchProvider = { _ in [:] }

        func makeEvaluation(exempt: Bool) -> WMController.WindowDecisionEvaluation {
            WMController.WindowDecisionEvaluation(
                token: scratchpadToken,
                facts: facts,
                decision: WindowDecision(
                    disposition: .floating,
                    source: .userRule(UUID()),
                    layoutDecisionKind: .explicitLayout,
                    workspaceName: nil,
                    ruleEffects: ManagedWindowRuleEffects(exemptFromParkingOcclusion: exempt),
                    admissionHints: ManagedWindowAdmissionHints(scratchpad: slot),
                    ruleProvenance: .none,
                    heuristicReasons: [],
                    deferredReason: nil
                ),
                appFullscreen: false,
                manualOverride: nil,
                admissionGeometry: nil
            )
        }

        // 1. Rule change grants exemptFromParkingOcclusion while parked in .scratchpad on the active workspace.
        controller.windowDispositionEvaluationForTests = { token in
            token == scratchpadToken ? makeEvaluation(exempt: true) : nil
        }
        let grantOutcome = await controller.reevaluateWindowRules(
            for: [.window(scratchpadToken)],
            context: .explicitRuleApply
        )
        XCTAssertTrue(grantOutcome.evaluatedAnyWindow)
        XCTAssertFalse(grantOutcome.stale)
        XCTAssertTrue(grantOutcome.relayoutNeeded)
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: scratchpadToken)?.reason, .scratchpad)
        let exemptScratchpadPark = try XCTUnwrap(controller.axManager.parkTargetFrame(for: scratchpadToken.windowId))
        XCTAssertEqual(exemptScratchpadPark, CGRect(x: 1599, y: 550, width: 640, height: 420))
        liveFrames[scratchpadToken] = exemptScratchpadPark
        XCTAssertEqual(
            controller.keepAliveLayoutClearance(for: monitor),
            ParkingEdgeKeepAliveReservation(top: 1, bottom: 0)
        )
        XCTAssertEqual(
            controller.layoutFrames(for: monitor, scale: 2).workingFrame,
            CGRect(x: 0, y: 0, width: 1600, height: 969)
        )

        // 2. Park a second exempt window (takes .left top), then revoke scratchpadToken's exemption:
        //    peerExempt promotes to .right top and scratchpadToken is displaced out of the 1pt corner slot.
        liveFrames[peerExempt] = peerFrame
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: peerExempt),
            pid: peerExempt.pid,
            windowId: peerExempt.windowId,
            to: workspaceOne,
            mode: .tiling,
            ruleEffects: Self.exemptEffects
        )
        let peerEntry = try XCTUnwrap(controller.workspaceManager.entry(for: peerExempt))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                peerEntry,
                monitor: monitor,
                side: .right,
                reason: .layoutTransient,
                observedFrame: peerFrame
            )
        )
        liveFrames[peerExempt] = controller.axManager.parkTargetFrame(for: peerExempt.windowId)
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: peerExempt.windowId),
            CGRect(x: -599, y: 570, width: 600, height: 400)
        )

        controller.windowDispositionEvaluationForTests = { token in
            token == scratchpadToken ? makeEvaluation(exempt: false) : nil
        }
        let revokeOutcome = await controller.reevaluateWindowRules(
            for: [.window(scratchpadToken)],
            context: .explicitRuleApply
        )
        XCTAssertTrue(revokeOutcome.evaluatedAnyWindow)
        XCTAssertFalse(revokeOutcome.stale)
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: scratchpadToken)?.reason, .scratchpad)
        XCTAssertEqual(
            controller.axManager.parkTargetFrame(for: peerExempt.windowId),
            CGRect(x: 1599, y: 570, width: 600, height: 400)
        )
        let displacedScratchpadPark = try XCTUnwrap(
            controller.axManager.parkTargetFrame(for: scratchpadToken.windowId)
        )
        XCTAssertEqual(displacedScratchpadPark.origin.x, 1599)
        XCTAssertEqual(displacedScratchpadPark.maxY, monitor.visibleFrame.maxY - 1)

        _ = controller.workspaceManager.removeWindow(pid: peerExempt.pid, windowId: peerExempt.windowId)
        XCTAssertEqual(controller.keepAliveLayoutClearance(for: monitor), .zero)
    }

    func testSettledKeepAliveParkProducesZeroRepeatedAXReapplyChurn() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "KeepAliveZeroChurn")
        let monitor = Self.makeMonitor(
            displayId: 550,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 970)
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceOne = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceOne, on: monitor.id))

        let exemptToken = WindowToken(pid: 55_001, windowId: 55_101)
        let axRef = WindowAdmissionTestSupport.axRef(for: exemptToken)
        _ = controller.workspaceManager.addWindow(
            axRef,
            pid: exemptToken.pid,
            windowId: exemptToken.windowId,
            to: workspaceOne,
            ruleEffects: Self.exemptEffects
        )
        let initialFrame = CGRect(x: 120, y: 140, width: 700, height: 500)
        var liveFrame = initialFrame
        controller.layoutRefreshController.fastFrameProvider = { _, _ in liveFrame }

        let initialEntry = try XCTUnwrap(controller.workspaceManager.entry(for: exemptToken))
        XCTAssertTrue(
            controller.layoutRefreshController.hideWindow(
                initialEntry,
                monitor: monitor,
                side: .right,
                reason: .layoutTransient,
                observedFrame: initialFrame
            )
        )
        let parkedFrame = try XCTUnwrap(controller.axManager.parkTargetFrame(for: exemptToken.windowId))
        XCTAssertEqual(parkedFrame, CGRect(x: 1599, y: 470, width: 700, height: 500))

        // Simulate AX verification completing at the keep-alive corner slot.
        if let pending = controller.axManager.pendingParkFrameRequest(for: exemptToken.windowId) {
            _ = controller.axManager.processParkFrameApplyResults([
                WindowAdmissionTestSupport.successfulFrameResult(request: pending)
            ])
        } else {
            let request = try XCTUnwrap(
                controller.axManager.prepareParkFrameApplications([
                    .init(pid: exemptToken.pid, window: axRef, frame: parkedFrame)
                ]).first
            )
            _ = controller.axManager.processParkFrameApplyResults([
                WindowAdmissionTestSupport.successfulFrameResult(request: request)
            ])
        }
        XCTAssertEqual(controller.axManager.verifiedParkFrame(for: exemptToken.windowId), parkedFrame)
        liveFrame = parkedFrame

        // Repeated hides and transient repair checks at the settled corner slot must not emit new AX/SLS park writes.
        let parkedEntry = try XCTUnwrap(controller.workspaceManager.entry(for: exemptToken))
        FrameApplyTrace.shared.beginCapture()
        defer { FrameApplyTrace.shared.endCapture() }

        for _ in 0 ..< 3 {
            XCTAssertTrue(
                controller.layoutRefreshController.hideWindow(
                    parkedEntry,
                    monitor: monitor,
                    side: .right,
                    reason: .layoutTransient,
                    observedFrame: parkedFrame
                )
            )
            controller.layoutRefreshController.repairLayoutTransientPark(
                for: parkedEntry,
                side: .right,
                observedFrame: parkedFrame
            )
        }

        let trace = FrameApplyTrace.shared.dump()
        XCTAssertFalse(trace.contains("park-ledger-prepared"))
        XCTAssertFalse(trace.contains("sls-park-submission"))
        XCTAssertNil(controller.axManager.pendingParkFrameRequest(for: exemptToken.windowId))
    }

    func testShellAndBarSurfacesExcludeFromScreenCapture() {
        XCTAssertEqual(WorkspaceBarInstance.surfacePolicy.capturePolicy, .excluded)

        let barPanel = WorkspaceBarPanel.defaultPanel()
        defer { barPanel.close() }
        XCTAssertGreaterThan(barPanel.windowNumber, 0)

        let previewPanel = WorkspaceBarPreviewPanel(ownedWindowRegistry: OwnedWindowRegistry())
        defer { previewPanel.close() }
        XCTAssertGreaterThan(previewPanel.windowNumber, 0)

        let islandContent = NSView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let islandPanel = ShellIslandPanel(content: islandContent)
        defer { islandPanel.close() }
        XCTAssertGreaterThan(islandPanel.windowNumber, 0)

        let popoutContent = NSView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let popoutPanel = ShellPopoutPanel(content: popoutContent)
        defer { popoutPanel.close() }
        XCTAssertGreaterThan(popoutPanel.windowNumber, 0)
    }

    private static func disableLayoutChrome(on controller: WMController) {
        controller.settings.workspaceBar.enabled = false
        controller.settings.borders.enabled = false
        controller.settings.gaps.outerGapLeft = 0
        controller.settings.gaps.outerGapRight = 0
        controller.settings.gaps.outerGapTop = 0
        controller.settings.gaps.outerGapBottom = 0
        controller.settings.gaps.fullscreenUsesOuterGaps = false
        controller.workspaceManager.setGaps(to: 0)
    }

    private static func makeMonitor(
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
