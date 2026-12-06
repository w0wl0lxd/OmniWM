// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class NiriGrowClampTests: NiriInteractionTestCase {
    func testGrowStepsStopAtTheWorkingSpan() {
        let change = NiriSizeChange.adjustProportion(10)
        var pixels: CGFloat = 400
        for _ in 0 ..< 10 {
            let spec = change.primarySpanSpec(currentPixels: pixels, axisSpan: 1600, gaps: 0)
            XCTAssertLessThanOrEqual(spec.value, 1)
            pixels = spec.value * 1600
        }
        XCTAssertEqual(pixels, 1600, accuracy: 0.001)
    }

    func testGrowFromAnOverWideColumnKeepsItsWidth() {
        let spec = NiriSizeChange.adjustProportion(10).primarySpanSpec(currentPixels: 2400, axisSpan: 1600, gaps: 0)
        XCTAssertEqual(spec.value, 1.5, accuracy: 0.001)
    }

    func testShrinkAfterTheClampStartsFromFullWidth() {
        let spec = NiriSizeChange.adjustProportion(-10).primarySpanSpec(currentPixels: 1600, axisSpan: 1600, gaps: 0)
        XCTAssertEqual(spec.value, 0.9, accuracy: 0.001)
    }

    func testRepeatedGrowCommandsLeaveTheColumnAtTheWorkingWidth() throws {
        for orientation in [Monitor.Orientation.horizontal, .vertical] {
            let engine = NiriLayoutEngine()
            let workspaceId = WorkspaceDescriptor.ID()
            let window = addWindow(engine, pid: 7_101, to: workspaceId)
            let column = try XCTUnwrap(engine.findColumn(containing: window, in: workspaceId))
            let horizontal = orientation == .horizontal
            if horizontal {
                column.width = .proportion(0.25)
            } else {
                column.height = .proportion(0.25)
            }
            var state = ViewportState()
            state.selectedNodeId = window.id
            let context = NiriInteractionContext(
                workspaceId: workspaceId, motion: .disabled, workingFrame: workingFrame, gaps: 0,
                orientation: orientation
            )
            for _ in 0 ..< 12 {
                engine.setContainerPrimarySpan(column, change: .adjustProportion(10), context: context, state: &state)
            }
            let spec = horizontal ? column.width : column.height
            XCTAssertEqual(spec.value, 1, accuracy: 0.001, "\(orientation)")
            XCTAssertTrue(spec.isProportion)
            XCTAssertTrue(horizontal ? column.isFullWidth : column.isFullHeight, "\(orientation)")
            let saved = horizontal ? column.savedWidth : column.savedHeight
            XCTAssertEqual(try XCTUnwrap(saved).value, 0.95, accuracy: 0.001, "\(orientation)")
        }
    }

    @MainActor
    func testRequestedSpanFollowsTheSpecBeforeMinimumsApply() throws {
        let engine = NiriLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        let window = addWindow(engine, pid: 7_102, to: workspaceId)
        let column = try XCTUnwrap(engine.findColumn(containing: window, in: workspaceId))
        let context = NiriInteractionContext(
            workspaceId: workspaceId, motion: .disabled, workingFrame: workingFrame, gaps: 10,
            orientation: .horizontal
        )
        column.width = .proportion(0.25)
        let quarter = NiriLayoutHandler.requestedPrimarySpan(of: column, context: context)
        XCTAssertEqual(quarter, (workingFrame.width - 10) * 0.25 - 10, accuracy: 0.001)
        column.width = .fixed(480)
        XCTAssertEqual(NiriLayoutHandler.requestedPrimarySpan(of: column, context: context), 480)
        column.isFullWidth = true
        XCTAssertEqual(
            NiriLayoutHandler.requestedPrimarySpan(of: column, context: context),
            (workingFrame.width - 10) - 10,
            accuracy: 0.001
        )
    }
}
