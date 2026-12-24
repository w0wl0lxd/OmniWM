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

        XCTAssertEqual(NativeAppMenuBarCollision.menuSpan(items: items), 8 + (298 - 8))
    }

    func testMeasuredSpanCountsTitlesThatContinuePastTheNotch() {
        let items: [NativeMenuBarItemMetric] = [
            .init(x: 8, width: 582, title: "A"),
            .init(x: 849, width: 160, title: "B")
        ]

        XCTAssertEqual(NativeAppMenuBarCollision.menuSpan(items: items), 590)
        XCTAssertEqual(NativeAppMenuBarCollision.menuSpan(items: items, notchOffset: 663.5), 1009)
        XCTAssertEqual(NativeAppMenuBarCollision.menuSpan(items: Array(items.prefix(1)), notchOffset: 663.5), 590)
    }

    func testMeasuredSpanDoesNotDependOnTheDisplayTheMenusWereReadFrom() {
        let items: [NativeMenuBarItemMetric] = [
            .init(x: -1912, width: 30, title: "Apple"),
            .init(x: -1882, width: 170, title: "Google Chrome for Testing"),
            .init(x: -1712, width: 50, title: "File")
        ]

        XCTAssertEqual(NativeAppMenuBarCollision.menuSpan(items: items), 8 + 250)
    }

    func testZeroedFramesFallBackToTitleWidthEstimation() {
        let items: [NativeMenuBarItemMetric] = [
            .init(x: 0, width: 0, title: "Apple"),
            .init(x: 0, width: 0, title: "Google Chrome for Testing"),
            .init(x: 0, width: 0, title: "File"),
            .init(x: 0, width: 0, title: "Edit")
        ]

        let span = NativeAppMenuBarCollision.menuSpan(
            items: items,
            titleWidth: { title, _ in CGFloat(title.count * 7) }
        )

        let expected: CGFloat = NativeAppMenuBarCollision.appleMenuLeadingWidth
            + (25 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
            + (4 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
            + (4 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
        XCTAssertEqual(span, expected)
    }

    func testHiddenMenuBarKeepsTheMeasuredFramesOfTheSameMenus() {
        let measured: [NativeMenuBarItemMetric] = [
            .init(x: 8, width: 30, title: "Apple"),
            .init(x: 38, width: 400, title: "Chrome")
        ]
        let hidden = measured.map { NativeMenuBarItemMetric(x: 0, width: 0, title: $0.title) }
        let otherApp: [NativeMenuBarItemMetric] = [
            .init(x: 0, width: 0, title: "Apple"),
            .init(x: 0, width: 0, title: "Finder")
        ]

        XCTAssertEqual(NativeAppMenuBarCollision.retainingMeasuredFrames(hidden, over: measured), measured)
        XCTAssertEqual(NativeAppMenuBarCollision.retainingMeasuredFrames(otherApp, over: measured), otherApp)
        XCTAssertEqual(NativeAppMenuBarCollision.retainingMeasuredFrames(measured, over: hidden), measured)
    }

    func testLeftmostIslandMinXIgnoresRightOfNotchAndZeroWidthPanels() {
        let rightOfNotchOnly = [CGRect(x: 880, y: 940, width: 160, height: 28)]
        XCTAssertNil(
            NativeAppMenuBarCollision.leftmostIslandMinX(
                panelFrames: rightOfNotchOnly,
                monitorMinX: 0,
                maxBoundaryX: 660
            )
        )

        let zeroWidth = [CGRect(x: 0, y: 0, width: 0, height: 0)]
        XCTAssertNil(
            NativeAppMenuBarCollision.leftmostIslandMinX(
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
            NativeAppMenuBarCollision.leftmostIslandMinX(
                panelFrames: splitPanels,
                monitorMinX: 0,
                maxBoundaryX: 660
            ),
            470
        )
    }

    func testNarrowMenuDoesNotCollideWithLeftWorkspaceIsland() {
        XCTAssertFalse(collides(menuSpan: 360, compact: false) { _ in 470 })
    }

    func testMenusOrIslandThatAreUnknownNeverCollide() {
        XCTAssertFalse(collides(menuSpan: nil, compact: false) { _ in 0 })
        XCTAssertFalse(collides(menuSpan: 900, compact: false) { _ in nil })
    }

    func testWideMenuCollidesAndUsesHysteresisWhenExitingCompactMode() {
        XCTAssertTrue(collides(menuSpan: 465, compact: false) { _ in 470 })
        XCTAssertTrue(collides(menuSpan: 450, compact: true) { _ in 470 })
        XCTAssertFalse(collides(menuSpan: 450, compact: false) { _ in 470 })
        XCTAssertFalse(collides(menuSpan: 430, compact: true) { _ in 470 })
    }

    func testIslandThatShrinksToClearTheMenusDoesNotCollideUntilItReachesItsMinimumWidth() {
        let islandAtMinimumWidth: CGFloat = 608
        let clampedIsland: (CGFloat) -> CGFloat? = {
            min($0 + WorkspaceBarGeometry.notchGap, islandAtMinimumWidth)
        }

        for compact in [false, true] {
            XCTAssertFalse(collides(menuSpan: 580, compact: compact, leftIslandMinX: clampedIsland))
            XCTAssertTrue(collides(menuSpan: 640, compact: compact, leftIslandMinX: clampedIsland))
        }
    }

    private func collides(
        menuSpan: CGFloat?,
        compact: Bool,
        leftIslandMinX: (CGFloat) -> CGFloat?
    ) -> Bool {
        NativeAppMenuBarCollision.collides(
            menuSpan: menuSpan,
            monitorMinX: 0,
            margin: WorkspaceBarGeometry.notchGap,
            currentlyCompact: compact,
            hysteresis: 16,
            leftIslandMinX: leftIslandMinX
        )
    }
}
