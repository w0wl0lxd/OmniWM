// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriFullSpanPresetTests: XCTestCase {
    func testTheFullSpanToggleLeavesAFullPresetForTheSpanBeforeIt() throws {
        for orientation in [Monitor.Orientation.horizontal, .vertical] {
            let (base, column, context) = try makeColumnAtHalfSpan(orientation: orientation)
            var fixture = base
            for expected in [CGFloat(0.75), 1] {
                fixture.engine.cycleColumnSpanAroundCentre(column, context: context, state: &fixture.state)
                XCTAssertEqual(spec(of: column, orientation), .proportion(expected))
            }
            XCTAssertFalse(isMarkedFull(column, orientation))
            XCTAssertFalse(fixture.engine.toggleColumnFullSpanAndBack(
                column, context: context, state: &fixture.state
            ))

            fixture.engine.toggleContainerFullPrimarySpan(column, context: context, state: &fixture.state)
            XCTAssertEqual(spec(of: column, orientation), .proportion(0.75))
            XCTAssertFalse(isMarkedFull(column, orientation))
            if orientation == .horizontal { XCTAssertEqual(column.presetWidthIdx, 1) }

            fixture.engine.toggleContainerFullPrimarySpan(column, context: context, state: &fixture.state)
            XCTAssertTrue(isMarkedFull(column, orientation))
            fixture.engine.toggleContainerFullPrimarySpan(column, context: context, state: &fixture.state)
            XCTAssertFalse(isMarkedFull(column, orientation))
            XCTAssertEqual(spec(of: column, orientation), .proportion(0.75))
        }
    }

    func testTheFullSpanToggleReturnsFromATitleBarDoubleClick() throws {
        for orientation in [Monitor.Orientation.horizontal, .vertical] {
            let (base, column, context) = try makeColumnAtHalfSpan(orientation: orientation)
            var fixture = base
            XCTAssertTrue(fixture.engine.toggleColumnFullSpanAndBack(
                column, context: context, state: &fixture.state
            ))
            XCTAssertEqual(spec(of: column, orientation), .proportion(1))

            fixture.engine.toggleContainerFullPrimarySpan(column, context: context, state: &fixture.state)
            XCTAssertEqual(spec(of: column, orientation), .proportion(0.5))
            XCTAssertFalse(isMarkedFull(column, orientation))
        }
    }

    func testCyclingForwardsFromAFullPresetStillWraps() throws {
        let (base, column, context) = try makeColumnAtHalfSpan(orientation: .horizontal)
        var fixture = base
        for expected in [CGFloat(0.75), 1, 0.5] {
            fixture.engine.cycleColumnSpanAroundCentre(column, context: context, state: &fixture.state)
            XCTAssertEqual(column.width, .proportion(expected))
        }
    }

    func testExpandingAColumnAtAFullPresetKeepsItFull() throws {
        for centerMode in [CenterFocusedColumn.never, .always] {
            let (base, column, context) = try makeColumnAtHalfSpan(
                orientation: .horizontal, centerMode: centerMode
            )
            var fixture = base
            for _ in 0 ..< 2 {
                fixture.engine.cycleColumnSpanAroundCentre(column, context: context, state: &fixture.state)
            }
            let span = column.cachedWidth

            fixture.engine.expandContainerToAvailablePrimarySpan(column, context: context, state: &fixture.state)

            XCTAssertEqual(column.width, .proportion(1))
            XCTAssertEqual(column.cachedWidth, span)
        }
    }

    func testAColumnThatOpenedFullReturnsToTheDefaultSpan() throws {
        for (defaultSpan, returns) in [(CGFloat(0.5), true), (CGFloat(1), false)] {
            let (base, column, context) = try makeColumnAtHalfSpan(orientation: .horizontal)
            var fixture = base
            fixture.engine.defaultContainerPrimarySpan = defaultSpan
            column.width = .proportion(1)
            column.presetWidthIdx = nil

            fixture.engine.toggleContainerFullPrimarySpan(column, context: context, state: &fixture.state)

            XCTAssertEqual(column.width, .proportion(returns ? 0.5 : 1))
            XCTAssertEqual(column.isFullWidth, !returns)
        }
    }

    private func makeColumnAtHalfSpan(
        orientation: Monitor.Orientation,
        centerMode: CenterFocusedColumn = .never
    ) throws -> (NiriStripFixture, NiriContainer, NiriInteractionContext) {
        let fixture = makeNiriStripFixture(spans: [485, 485], activeIndex: 0, centerMode: centerMode)
        fixture.engine.presetContainerPrimarySpans = [.proportion(0.5), .proportion(0.75), .proportion(1)]
        for column in fixture.engine.columns(in: fixture.workspaceId) {
            column.width = .proportion(0.5)
            column.presetWidthIdx = 0
            column.height = .proportion(0.5)
            column.cachedHeight = 385
        }
        let column = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).first)
        return (fixture, column, makeNiriStripContext(fixture, motion: .disabled).oriented(orientation))
    }

    private func spec(of column: NiriContainer, _ orientation: Monitor.Orientation) -> ProportionalSize {
        orientation == .horizontal ? column.width : column.height
    }

    private func isMarkedFull(_ column: NiriContainer, _ orientation: Monitor.Orientation) -> Bool {
        orientation == .horizontal ? column.isFullWidth : column.isFullHeight
    }
}
