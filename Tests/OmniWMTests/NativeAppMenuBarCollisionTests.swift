// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class NativeAppMenuBarCollisionTests: XCTestCase {
    func testMeasuredSpanUsesContiguousLeadingClusterAndIgnoresRightExtras() {
        let items: [NativeMenuBarItemMetric] = [
            .init(x: 8, width: 30, title: "Apple"),
            .init(x: 38, width: 170, title: "Google Chrome for Testing"),
            .init(x: 208, width: 42, title: "File"),
            .init(x: 250, width: 48, title: "Help"),
            .init(x: 920, width: 32, title: "ControlCenter")
        ]

        let rightEdge = NativeAppMenuBarCollision.menuRightEdge(
            items: items,
            monitorMinX: 0
        )

        XCTAssertEqual(rightEdge, 8 + (298 - 8))
    }

    func testMeasuredSpanProjectsOntoSecondaryMonitorOrigin() {
        // AX reports coordinates on the external screen at x = -1920, while the built-in display starts at x = 0.
        let items: [NativeMenuBarItemMetric] = [
            .init(x: -1912, width: 30, title: "Apple"),
            .init(x: -1882, width: 170, title: "Google Chrome for Testing"),
            .init(x: -1712, width: 50, title: "File")
        ]

        let rightEdgeOnBuiltIn = NativeAppMenuBarCollision.menuRightEdge(
            items: items,
            monitorMinX: 0
        )

        XCTAssertEqual(rightEdgeOnBuiltIn, 8 + 250)
    }

    func testZeroedFramesFallBackToTitleWidthEstimation() {
        let items: [NativeMenuBarItemMetric] = [
            .init(x: 0, width: 0, title: "Apple"),
            .init(x: 0, width: 0, title: "Google Chrome for Testing"),
            .init(x: 0, width: 0, title: "File"),
            .init(x: 0, width: 0, title: "Edit")
        ]

        let rightEdge = NativeAppMenuBarCollision.menuRightEdge(
            items: items,
            monitorMinX: 100,
            titleWidth: { title, _ in CGFloat(title.count * 7) }
        )

        let expected: CGFloat = 100
            + NativeAppMenuBarCollision.appleMenuLeadingWidth
            + (25 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
            + (4 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
            + (4 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
        XCTAssertEqual(rightEdge, expected)
    }

    func testLeftOfNotchIslandMinXIgnoresRightOfNotchAndZeroWidthPanels() {
        let rightOfNotchOnly = [CGRect(x: 880, y: 940, width: 160, height: 28)]
        XCTAssertNil(
            NativeAppMenuBarCollision.leftOfNotchIslandMinX(
                panelFrames: rightOfNotchOnly,
                monitorMinX: 0,
                maxBoundaryX: 660
            )
        )

        let zeroWidth = [CGRect(x: 0, y: 0, width: 0, height: 0)]
        XCTAssertNil(
            NativeAppMenuBarCollision.leftOfNotchIslandMinX(
                panelFrames: zeroWidth,
                monitorMinX: 0,
                maxBoundaryX: 660
            )
        )

        let splitPanels = [
            CGRect(x: 470, y: 940, width: 180, height: 28),
            CGRect(x: 860, y: 940, width: 160, height: 28)
        ]
        XCTAssertEqual(
            NativeAppMenuBarCollision.leftOfNotchIslandMinX(
                panelFrames: splitPanels,
                monitorMinX: 0,
                maxBoundaryX: 660
            ),
            470
        )
    }

    func testNarrowMenuDoesNotCollideWithLeftWorkspaceIsland() {
        XCTAssertFalse(
            NativeAppMenuBarCollision.collides(
                menuRightEdge: 360,
                leftIslandMinX: 470,
                margin: 12,
                currentlyCompact: false
            )
        )
    }

    func testWideMenuCollidesAndUsesHysteresisWhenExitingCompactMode() {
        XCTAssertTrue(
            NativeAppMenuBarCollision.collides(
                menuRightEdge: 465,
                leftIslandMinX: 470,
                margin: 12,
                currentlyCompact: false
            )
        )

        XCTAssertTrue(
            NativeAppMenuBarCollision.collides(
                menuRightEdge: 450,
                leftIslandMinX: 470,
                margin: 12,
                currentlyCompact: true,
                hysteresis: 16
            )
        )

        XCTAssertFalse(
            NativeAppMenuBarCollision.collides(
                menuRightEdge: 430,
                leftIslandMinX: 470,
                margin: 12,
                currentlyCompact: true,
                hysteresis: 16
            )
        )
    }
}
