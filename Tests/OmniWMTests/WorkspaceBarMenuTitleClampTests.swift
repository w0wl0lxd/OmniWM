// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class WorkspaceBarMenuTitleClampTests: XCTestCase {
    private let monitor = Monitor(
        id: Monitor.ID(displayId: 1),
        displayId: 1,
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
        hasNotch: true,
        notchRange: 656 ... 856,
        name: "Test"
    )

    private func makeResolved(notchMode: WorkspaceBarNotchMode) -> ResolvedBarSettings {
        ResolvedBarSettings(
            enabled: true,
            showLabels: true,
            showFloatingWindows: false,
            deduplicateAppIcons: false,
            hideEmptyWorkspaces: false,
            excludedBundleIDs: [],
            reserveLayoutSpace: false,
            notchMode: notchMode,
            notchActiveZoneWidth: 180,
            systemStatsButton: false,
            position: .overlappingMenuBar,
            windowLevel: .popup,
            height: 24,
            backgroundOpacity: 0.1,
            inactiveIconOpacity: nil,
            transparentBackground: false,
            solidBlackBackground: false,
            showItemBackgrounds: true,
            showAccentHighlights: true,
            xOffset: 0,
            yOffset: 0,
            accentColor: nil,
            textColor: nil
        )
    }

    private func geometry(_ resolved: ResolvedBarSettings, extent: CGFloat?) -> WorkspaceBarGeometry {
        WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true, menuTitleExtent: extent)
    }

    private func split(_ mode: WorkspaceBarNotchMode, extent: CGFloat?, activeWidth: CGFloat) throws
        -> WorkspaceBarSplitLayout
    {
        let resolved = makeResolved(notchMode: mode)
        return try XCTUnwrap(geometry(resolved, extent: extent).splitFrame(
            activeWidth: activeWidth,
            secondaryWidth: 10000,
            monitor: monitor,
            resolved: resolved
        ))
    }

    func testActiveLeftIslandStopsANotchGapPastTheLastTitle() throws {
        let extent: CGFloat = 300
        let layout = try split(.splitActiveLeft, extent: extent, activeWidth: 10000)

        XCTAssertEqual(layout.activeFrame.minX, extent + WorkspaceBarGeometry.notchGap)
        XCTAssertEqual(layout.activeFrame.maxX, 648)
        XCTAssertEqual(try split(.splitActiveLeft, extent: nil, activeWidth: 10000).activeFrame.minX, 0)
    }

    func testClampLeavesAnIslandThatAlreadyClearsTheTitlesAlone() throws {
        let clamped = try split(.splitActiveLeft, extent: 300, activeWidth: 100)
        let free = try split(.splitActiveLeft, extent: nil, activeWidth: 100)

        XCTAssertEqual(clamped, free)
    }

    func testIslandKeepsItsMinimumWidthWhenTitlesReachTheNotch() throws {
        let layout = try split(.splitActiveLeft, extent: 640, activeWidth: 10000)

        XCTAssertEqual(layout.activeFrame.width, WorkspaceBarGeometry.minimumIslandWidth)
        XCTAssertEqual(layout.activeFrame.maxX, 648)
    }

    func testActiveRightClampsTheSecondaryIslandThatSitsLeftOfTheNotch() throws {
        let extent: CGFloat = 300
        let layout = try split(.splitActiveRight, extent: extent, activeWidth: 200)
        let free = try split(.splitActiveRight, extent: nil, activeWidth: 200)

        XCTAssertEqual(try XCTUnwrap(layout.secondaryFrame).minX, extent + WorkspaceBarGeometry.notchGap)
        XCTAssertEqual(try XCTUnwrap(layout.secondaryFrame).maxX, 648)
        XCTAssertEqual(layout.activeFrame, free.activeFrame)
    }

    func testRightOfNotchMovesOnlyWhenTitlesRunPastTheNotch() {
        let resolved = makeResolved(notchMode: .rightOfNotch)
        func frame(_ extent: CGFloat?) -> CGRect {
            geometry(resolved, extent: extent).frame(fittingLength: 200, monitor: monitor, resolved: resolved)
        }

        XCTAssertEqual(frame(nil).minX, 864)
        XCTAssertEqual(frame(300).minX, 864)
        XCTAssertEqual(frame(900).minX, 900 + WorkspaceBarGeometry.notchGap)
        XCTAssertEqual(frame(900).width, 200)
    }

    func testNilExtentKeepsTodaysLayoutInEveryMode() {
        for mode in WorkspaceBarNotchMode.allCases {
            let resolved = makeResolved(notchMode: mode)
            let plain = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
            XCTAssertEqual(geometry(resolved, extent: nil), plain, "\(mode)")
            XCTAssertEqual(
                geometry(resolved, extent: nil).frame(fittingLength: 300, monitor: monitor, resolved: resolved),
                plain.frame(fittingLength: 300, monitor: monitor, resolved: resolved),
                "\(mode)"
            )
        }
    }

    func testExtentReadsTheRightMostTitleRelativeToItsDisplay() {
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        let titles = [
            CGRect(x: 12, y: 0, width: 24, height: 24),
            CGRect(x: 40, y: 0, width: 60, height: 24),
            CGRect(x: 400, y: 0, width: 50, height: 24)
        ]

        XCTAssertEqual(FrontmostMenuTitles.extent(titleFrames: titles, displays: [main, external]), 450)
        let shifted = titles.map { $0.offsetBy(dx: 1512, dy: 0) }
        XCTAssertEqual(FrontmostMenuTitles.extent(titleFrames: shifted, displays: [main, external]), 450)
    }

    func testExtentIsNilWithoutUsableTitles() {
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)

        XCTAssertNil(FrontmostMenuTitles.extent(titleFrames: [], displays: [main]))
        XCTAssertNil(FrontmostMenuTitles.extent(titleFrames: [.zero], displays: [main]))
        XCTAssertNil(FrontmostMenuTitles.extent(
            titleFrames: [CGRect(x: 5000, y: 0, width: 40, height: 24)],
            displays: [main]
        ))
    }

    @MainActor
    func testWatcherPublishesThenFallsBackToNilWhenTheReadFails() async {
        final class Reads: @unchecked Sendable {
            private let lock = NSLock()
            private var frames: [CGRect]? = [CGRect(x: 380, y: 0, width: 50, height: 24)]
            var value: [CGRect]? {
                get { lock.withLock { frames } }
                set { lock.withLock { frames = newValue } }
            }
        }
        let reads = Reads()
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let watcher = FrontmostMenuTitleWatcher(read: { _ in reads.value }, displays: { [main] })
        final class Changes {
            var extents: [CGFloat?] = []
        }
        let changes = Changes()
        let first = expectation(description: "extent published")
        let second = expectation(description: "extent cleared")
        watcher.onChange = {
            changes.extents.append(watcher.extent)
            (changes.extents.count == 1 ? first : second).fulfill()
        }

        watcher.refresh(pid: 1)
        await fulfillment(of: [first], timeout: failureBound)
        reads.value = nil
        watcher.refresh(pid: 1)
        await fulfillment(of: [second], timeout: failureBound)

        XCTAssertEqual(changes.extents, [430, nil])
    }
}
