// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class HiddenWindowRevealTests: XCTestCase {
    private let monitor = HiddenPlacementMonitorContext(
        id: Monitor.ID(displayId: 900_100),
        frame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
        visibleFrame: CGRect(x: 0, y: 0, width: 1800, height: 1130)
    )

    func testEffectiveRevealIsOnePointOrZero() {
        XCTAssertEqual(HiddenWindowPlacementResolver.effectiveReveal(baseReveal: 1.0), 1.0)
        XCTAssertEqual(HiddenWindowPlacementResolver.effectiveReveal(baseReveal: 0), 0)
    }

    func testHiddenWindowKeepsAtLeastOnePointOnScreen() {
        let size = CGSize(width: 230, height: 408)
        let origin = HiddenWindowPlacementResolver(
            monitor: monitor,
            monitors: [monitor]
        ).placement(
            for: size,
            requestedEdge: .minimum,
            orthogonalOrigin: 268,
            baseReveal: 1.0,
            orientation: .horizontal
        ).origin

        let onScreenWidth = (origin.x + size.width) - monitor.frame.minX
        XCTAssertGreaterThanOrEqual(onScreenWidth, 1.0)
        XCTAssertEqual(origin.x.rounded(), origin.x)
    }

    func testTransientPlacementKeepsAtLeastOnePointOnScreen() {
        let size = CGSize(width: 893, height: 1130)
        let placement = HiddenWindowPlacementResolver(
            monitor: monitor,
            monitors: [monitor]
        ).placement(
            for: size,
            requestedEdge: .minimum,
            orthogonalOrigin: 0,
            baseReveal: 1.0,
            orientation: .horizontal
        )

        let onScreenWidth = (placement.origin.x + size.width) - monitor.frame.minX
        XCTAssertGreaterThanOrEqual(onScreenWidth, 1.0)
    }

    func testMaximumEdgeKeepsAtLeastOnePointOnScreen() {
        let size = CGSize(width: 893, height: 1130)
        let placement = HiddenWindowPlacementResolver(
            monitor: monitor,
            monitors: [monitor]
        ).placement(
            for: size,
            requestedEdge: .maximum,
            orthogonalOrigin: 0,
            baseReveal: 1.0,
            orientation: .horizontal
        )

        let onScreenWidth = monitor.frame.maxX - placement.origin.x
        XCTAssertGreaterThanOrEqual(onScreenWidth, 1.0)
    }

    func testDockAndMenuBarInsetsAnchorHiddenPlacementToPhysicalDisplayFrame() {
        let insetMonitor = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 900_101),
            frame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
            visibleFrame: CGRect(x: 72, y: 80, width: 1656, height: 1050)
        )
        let resolver = HiddenWindowPlacementResolver(monitor: insetMonitor, monitors: [insetMonitor])
        let size = CGSize(width: 600, height: 900)

        let leftPlacement = resolver.placement(
            for: size,
            requestedEdge: .minimum,
            orthogonalOrigin: 80,
            baseReveal: 1.0,
            orientation: .horizontal
        )
        XCTAssertEqual(leftPlacement.origin.x, insetMonitor.frame.minX - size.width + 1.0)
        XCTAssertEqual(leftPlacement.frame(for: size).maxX - insetMonitor.frame.minX, 1.0)

        let rightPlacement = resolver.placement(
            for: size,
            requestedEdge: .maximum,
            orthogonalOrigin: 80,
            baseReveal: 1.0,
            orientation: .horizontal
        )
        XCTAssertEqual(rightPlacement.origin.x, insetMonitor.frame.maxX - 1.0)
        XCTAssertEqual(insetMonitor.frame.maxX - rightPlacement.frame(for: size).minX, 1.0)

        let bottomPlacement = resolver.placement(
            for: size,
            requestedEdge: .minimum,
            orthogonalOrigin: 72,
            baseReveal: 1.0,
            orientation: .vertical
        )
        XCTAssertEqual(bottomPlacement.origin.y, insetMonitor.frame.minY - size.height + 1.0)
        XCTAssertEqual(bottomPlacement.frame(for: size).maxY - insetMonitor.frame.minY, 1.0)

        let topPlacement = resolver.placement(
            for: size,
            requestedEdge: .maximum,
            orthogonalOrigin: 72,
            baseReveal: 1.0,
            orientation: .vertical
        )
        XCTAssertEqual(topPlacement.origin.y, insetMonitor.frame.maxY - 1.0)
        XCTAssertEqual(insetMonitor.frame.maxY - topPlacement.frame(for: size).minY, 1.0)
    }

    func testSharedEdgeFallbackUsesPhysicalDisplayFrameWithDockInsets() {
        let leftMonitor = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 900_102),
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 70, y: 0, width: 1370, height: 865)
        )
        let rightMonitor = HiddenPlacementMonitorContext(
            id: Monitor.ID(displayId: 900_103),
            frame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1370, height: 865)
        )
        let resolver = HiddenWindowPlacementResolver(
            monitor: leftMonitor,
            monitors: [leftMonitor, rightMonitor]
        )
        let size = CGSize(width: 500, height: 800)

        let placement = resolver.placement(
            for: size,
            requestedEdge: .maximum,
            orthogonalOrigin: 20,
            baseReveal: 1.0,
            orientation: .horizontal
        )

        XCTAssertEqual(placement.resolvedEdge, .minimum)
        XCTAssertEqual(placement.origin.x, leftMonitor.frame.minX - size.width + 1.0)
        XCTAssertTrue(placement.frame(for: size).intersection(rightMonitor.frame).isNull)
    }
}
