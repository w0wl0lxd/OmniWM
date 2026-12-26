// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class NiriGestureLandingTests: XCTestCase {
    private let viewport = NiriViewportGeometry(gap: 10, viewportSpan: 100, orientation: .horizontal)

    private func column(_ width: CGFloat) -> NiriContainer {
        let column = NiriContainer()
        column.cachedWidth = width
        column.cachedHeight = width * 2
        return column
    }

    private func snapGeometry() throws -> NiriGestureSnapPlan.Geometry {
        let strip = try XCTUnwrap(NiriGestureStrip(columns: [column(40), column(30)], geometry: viewport))
        return .init(viewport: viewport, centerMode: .onOverflow, alwaysCenterSingleColumn: false, strip: strip)
    }

    func testNearestPointPreservesLowerPositionAndFirstSourceForTies() throws {
        var plan = try NiriGestureSnapPlan(geometry: snapGeometry(), projectedViewPos: 50)
        plan.appendPoint(.nan, columnIndex: 2)
        XCTAssertNil(plan.closestPoint)
        plan.appendPoint(60, columnIndex: 1)
        plan.appendPoint(40, columnIndex: 0)
        plan.appendPoint(40, columnIndex: 1, isOverscrollBoundary: true)
        XCTAssertEqual(plan.closestPoint?.columnIndex, 0)
        XCTAssertEqual(plan.closestPoint?.isOverscrollBoundary, false)
    }

    func testOverflowUsesTheSameRetinaPixelThresholdAsKeyboardFocus() throws {
        let geometry = try snapGeometry()
        let current = column(40)
        let pair = geometry.snapPair(
            containerPosition: 0, column: current, previousContainerSpan: 30.3, nextContainerSpan: 30.2
        )
        XCTAssertEqual(pair.leading, -10)
        XCTAssertEqual(pair.trailing, 70)
    }

    func testLongStripFindsTheLastFullyVisibleColumnInEitherDirection() {
        let columns = (0 ..< 2000).map { _ in column(1) }
        let geometry = NiriViewportGeometry(gap: 0, viewportSpan: 1000, orientation: .horizontal)
        var state = ViewportState()
        state.endGesture(
            currentOffset: 0, projectedOffset: 0, columns: columns, geometry: geometry, motion: .disabled
        )
        XCTAssertEqual(state.activeColumnIndex, 999)
        XCTAssertEqual(state.viewOffset, -999)
        state = ViewportState()
        state.activeColumnIndex = 1999
        state.endGesture(
            currentOffset: -998.5, projectedOffset: -999, columns: columns, geometry: geometry, motion: .disabled
        )
        XCTAssertEqual(state.activeColumnIndex, 1000)
        XCTAssertEqual(state.viewOffset, 0)
    }

    func testPortraitStripSnapshotsRenderedHeightsAndOnlyInteriorGaps() throws {
        let columns = [column(20), column(10), column(5)]
        let vertical = NiriViewportGeometry(gap: 3, viewportSpan: 50, orientation: .vertical)
        let strip = try XCTUnwrap(NiriGestureStrip(columns: columns, geometry: vertical))
        columns[0].cachedHeight = 80
        XCTAssertEqual(strip.positions, [0, 43, 66])
        XCTAssertEqual(strip.spans, [40, 20, 10])
        XCTAssertEqual(strip.total, 76)
    }

    func testMomentumSkipsCollapsedColumnInsideGap() throws {
        let strip = try XCTUnwrap(NiriGestureStrip(columns: [column(10), column(0), column(10)], geometry: viewport))
        let plan = NiriGestureMomentumPlan(viewportSpan: 2, strip: strip, viewStartBounds: 0 ... 38)
        let landing = plan.landing(activeIndex: 1, currentOffset: -1)
        XCTAssertEqual(landing.normalizedActiveColumn, 0)
        XCTAssertEqual(landing.finalOffset, 19)
    }

    func testRejectedStripCannotLandOnGapsAloneOrReverseDirection() {
        for span in [CGFloat.nan, .infinity, -1] {
            XCTAssertNil(NiriGestureStrip(columns: [column(100), column(span)], geometry: viewport))
        }
        XCTAssertNil(NiriGestureStrip(columns: [column(0), column(0)], geometry: viewport))
    }

    func testMomentumUsesCurrentOffsetWhenProjectionIsInvalid() {
        var state = ViewportState()
        state.endGesture(
            currentOffset: 13, projectedOffset: .nan, columns: [column(200)], geometry: viewport,
            motion: .disabled, snapToColumn: false
        )
        XCTAssertEqual(state.viewOffset, 13)
    }

    func testEmptyStripClearsSelectionAndPreservesLastFiniteOffset() {
        var state = ViewportState()
        state.activeColumnIndex = 3
        state.viewOffset = 7
        state.activatePrevColumnOnRemoval = 12
        state.endGesture(
            currentOffset: .infinity, projectedOffset: 24, columns: [], geometry: viewport, motion: .disabled
        )
        XCTAssertEqual(state.activeColumnIndex, 0)
        XCTAssertEqual(state.viewOffset, 7)
        XCTAssertNil(state.activatePrevColumnOnRemoval)
    }

    func testStaleIndicesAtBothEndsClampBeforeCalculatingPositions() {
        var state = ViewportState()
        for index in [Int.min, Int.max] {
            state.activeColumnIndex = index
            state.endGesture(
                currentOffset: 0, projectedOffset: 0, columns: [column(100), column(100)],
                geometry: viewport, motion: .disabled
            )
            XCTAssertEqual(state.activeColumnIndex, index < 0 ? 0 : 1)
            XCTAssertEqual(state.viewOffset, 0)
        }
        XCTAssertEqual(state.columnX(at: -1, columns: [column(100)], gap: 10), 0)
    }

    func testInvalidViewportCancelsBothLandingPoliciesAtCurrentOffset() {
        let invalid = NiriViewportGeometry(gap: 1, viewportSpan: .nan, orientation: .vertical)
        for snap in [false, true] {
            var state = ViewportState()
            state.endGesture(
                currentOffset: 7, projectedOffset: 50, columns: [column(60)], geometry: invalid,
                motion: .disabled, snapToColumn: snap
            )
            XCTAssertEqual(state.viewOffset, 7)
        }
    }

    func testInvalidWorkingAreaDoesNotDisplaceTheParent() {
        let frame = CGRect(x: -400, y: 200, width: 300, height: 500)
        let geometry = NiriViewportGeometry(
            gap: -4, viewportSpan: 300, orientation: .horizontal, workingArea: .zero, viewFrame: frame, scale: .nan
        )
        let areas = ViewportFittingAreas(geometry: geometry)
        XCTAssertEqual(geometry.gap, 0)
        XCTAssertEqual(areas.scale, 1)
        XCTAssertEqual(areas.working, CGRect(origin: .zero, size: frame.size))
        XCTAssertEqual(areas.parent, areas.working)
    }

    func testInvalidParentUsesValidWorkingAreaInPortrait() {
        let frame = CGRect(x: 80, y: 90, width: 70, height: 120)
        let areas = ViewportFittingAreas(geometry: NiriViewportGeometry(
            gap: .infinity, viewportSpan: 150, orientation: .vertical, workingArea: frame, viewFrame: .null
        ))
        XCTAssertEqual(areas.parent, CGRect(origin: .zero, size: frame.size))
    }

    func testOverscrollRejectsInvalidGeometryAndCapsVisibleFraction() {
        let invalid = NiriEdgeOverscroll.enabled(visibleFraction: .nan)
        XCTAssertNil(invalid.bounds(firstSpan: 10, lastSpan: 20, totalSpan: 30, viewportSpan: 20, gap: 0))
        let full = NiriEdgeOverscroll.enabled(visibleFraction: 4)
        XCTAssertNil(full.bounds(firstSpan: 10, lastSpan: 20, totalSpan: .nan, viewportSpan: 20, gap: 0))
        XCTAssertEqual(full.bounds(firstSpan: 10, lastSpan: 20, totalSpan: 30, viewportSpan: 20, gap: 0), -10 ... 10)
    }

    func testNarrowNeighborOnlyReservesItsOwnWidth() {
        let room = StripEndPeekRoom(farSpans: [20], inset: 10, viewSpan: 100, peek: 76, gap: 10)
        XCTAssertEqual(room.cappedSpan(70), 60)
    }

    func testRetinaFallbackCanUseAnIsolatedHalfPointAtTouchingIntervals() {
        let areas = ViewportFittingAreas(geometry: NiriViewportGeometry(
            gap: 5, viewportSpan: 30, orientation: .horizontal, scale: 2,
            edgePeeks: EdgePeekSpans(leading: 16, trailing: 11)
        ))
        let spans: [CGFloat] = [18.5, 7.5]
        let viewStart = areas.nearestViewStartShowingEdgePeeks(
            0, count: spans.count, gap: 5, within: 0.5 ... 0.5
        ) { spans[$0] }
        XCTAssertEqual(viewStart, 0.5)
    }

    func testDisabledPeekSidesDoNotRequireRestoration() {
        let geometry = NiriViewportGeometry(
            gap: 5, viewportSpan: 30, orientation: .horizontal, edgePeeks: .init(leading: 0, trailing: 0)
        )
        XCTAssertNil(geometry.edgePeeks)
    }
}
