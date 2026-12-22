// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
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

    func testZeroedAppMenusWithNonZeroRightExtraFallBackToTitleEstimationWithoutFlicker() {
        let items: [NativeMenuBarItemMetric] = [
            .init(x: 0, width: 0, title: "Apple"),
            .init(x: 0, width: 0, title: "Google Chrome for Testing"),
            .init(x: 0, width: 0, title: "File"),
            .init(x: 0, width: 0, title: "Edit"),
            .init(x: 920, width: 32, title: "ControlCenter")
        ]

        let rightEdge = NativeAppMenuBarCollision.menuRightEdge(
            items: items,
            monitorMinX: 0,
            titleWidth: { title, _ in CGFloat(title.count * 7) }
        )

        let expected: CGFloat = NativeAppMenuBarCollision.appleMenuLeadingWidth
            + (25 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
            + (4 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
            + (4 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
        XCTAssertEqual(rightEdge, expected)
    }

    func testMenuBarExtrasFlaggedAreExcludedFromBothMeasuredAndFallbackSpan() {
        let items: [NativeMenuBarItemMetric] = [
            .init(x: 0, width: 0, title: "Apple"),
            .init(x: 0, width: 0, title: "Xcode"),
            .init(x: 0, width: 0, title: "File"),
            .init(x: 0, width: 0, title: "Wi-Fi", isMenuBarExtra: true)
        ]

        let rightEdge = NativeAppMenuBarCollision.menuRightEdge(
            items: items,
            monitorMinX: 0,
            titleWidth: { title, _ in CGFloat(title.count * 7) }
        )

        let expected: CGFloat = NativeAppMenuBarCollision.appleMenuLeadingWidth
            + (5 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
            + (4 * 7 + NativeAppMenuBarCollision.itemHorizontalPadding)
        XCTAssertEqual(rightEdge, expected)
    }

    @MainActor
    func testCompactAppleMenuPanelAppliesWindowLevelYOffsetConstraintAndFrameTracking() {
        let monitor = Monitor(
            id: .init(displayId: 11),
            displayId: 11,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            hasNotch: false,
            name: "HiddenMenuBar"
        )
        let settings = WorkspaceBarSettings()
        settings.position = .overlappingMenuBar
        settings.height = 30
        settings.yOffset = -4
        settings.windowLevel = .floating
        let resolved = settings.resolved(for: monitor)
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)

        let frame = CompactAppleMenuPanel.frame(for: monitor, geometry: geometry, resolved: resolved)
        let expectedBarOriginY = WorkspaceBarGeometry.overMenuBarOriginY(
            monitor: monitor,
            resolved: resolved,
            barHeight: geometry.barHeight
        )
        XCTAssertEqual(frame.minX, monitor.frame.minX + CompactAppleMenuPanel.leadingInset)
        XCTAssertEqual(frame.width, CompactAppleMenuPanel.pillWidth)
        XCTAssertEqual(frame.height, 24)
        XCTAssertEqual(frame.minY, expectedBarOriginY + floor((30 - 24) / 2))
        XCTAssertLessThanOrEqual(frame.maxY, monitor.frame.maxY)

        let panel = WorkspaceBarPanel.defaultPanel()
        defer { panel.close() }
        let compact = CompactAppleMenuPanel(
            panel: panel,
            resolved: resolved,
            monitor: monitor,
            backgroundOpacity: 0.6,
            appearance: nil,
            onTap: {}
        )
        XCTAssertEqual(panel.level.rawValue, NSWindow.Level.statusBar.rawValue + 1)
        XCTAssertEqual(panel.collectionBehavior, [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary])

        settings.windowLevel = .screensaver
        compact.applySettings(resolved: settings.resolved(for: monitor), monitor: monitor)
        XCTAssertEqual(panel.level, .screenSaver)

        var applyCount = 0
        let applier: (WorkspaceBarPanel, NSRect) -> Void = { target, rect in
            // Simulate macOS constraining the frame differently from requested rect.
            target.setFrame(rect.offsetBy(dx: 0, dy: -2), display: false)
            applyCount += 1
        }
        compact.applyFrame(frame, using: applier)
        compact.applyFrame(frame, using: applier)
        XCTAssertEqual(applyCount, 1)
    }

    @MainActor
    func testWatcherHandleAXMenuChangeInvalidatesCacheAndCoalescesRefresh() async {
        var reads = 0
        var changes = 0
        let watcher = NativeAppMenuBarWatcher(
            readMenuItems: { _ in
                reads += 1
                return [
                    .init(x: 8, width: 30, title: "Apple"),
                    .init(x: 38, width: CGFloat(100 + reads * 20), title: "Safari")
                ]
            },
            targetPid: { 4242 },
            observesSystemAX: false,
            onChange: {
                changes += 1
            }
        )
        watcher.setActive(true)
        defer { watcher.setActive(false) }

        let initial = watcher.currentMenuItems()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(initial.last?.width, 120)
        // Cached without AX invalidation.
        _ = watcher.currentMenuItems()
        XCTAssertEqual(reads, 1)

        watcher.handleAXMenuChange()
        watcher.handleAXMenuChange()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(changes, 1)

        let refreshed = watcher.currentMenuItems()
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(refreshed.last?.width, 140)
    }

    @MainActor
    func testWatcherHandleAppActivationSchedulesFollowUpWhenOnChangeIsDeferred() async {
        @MainActor
        final class ActivationState {
            var currentPid: pid_t = 1001
            var newAppMenuReady = false
            var changes = 0
        }
        let state = ActivationState()
        let watcher = NativeAppMenuBarWatcher(
            readMenuItems: { pid in
                if pid == 1001 {
                    return [
                        .init(x: 8, width: 30, title: "Apple"),
                        .init(x: 38, width: 90, title: "Finder"),
                        .init(x: 128, width: 42, title: "File"),
                        .init(x: 170, width: 44, title: "Edit"),
                        .init(x: 214, width: 48, title: "View")
                    ]
                }
                if !state.newAppMenuReady {
                    return [
                        .init(x: 8, width: 30, title: "Apple"),
                        .init(x: 38, width: 180, title: "ElectronApp")
                    ]
                }
                return [
                    .init(x: 8, width: 30, title: "Apple"),
                    .init(x: 38, width: 180, title: "ElectronApp"),
                    .init(x: 218, width: 42, title: "File"),
                    .init(x: 260, width: 44, title: "Edit"),
                    .init(x: 304, width: 52, title: "Window")
                ]
            },
            targetPid: { state.currentPid },
            observesSystemAX: false,
            onChange: {
                // Simulates requestWorkspaceBarRefresh() scheduling a deferred reconciliation
                // without synchronously calling watcher.currentMenuItems().
                state.changes += 1
            }
        )
        watcher.setActive(true)
        defer { watcher.setActive(false) }

        // Prime cache with previous rich-menu application (> 2 items).
        XCTAssertEqual(watcher.currentMenuItems().count, 5)

        // Activate a newly launching application whose menu bar still has <= 2 items at 250ms.
        state.currentPid = 2002
        watcher.handleAppActivation()
        XCTAssertEqual(state.changes, 1)

        try? await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(state.changes, 2)
        XCTAssertEqual(watcher.currentMenuItems().count, 2)

        // Populate full menu bar before the 750ms follow-up recheck fires.
        state.newAppMenuReady = true
        try? await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(state.changes, 3)
        XCTAssertEqual(watcher.currentMenuItems().count, 5)
    }
}
