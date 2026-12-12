// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriMonitorSpanInvalidationTests: XCTestCase {
    private struct Fixture {
        let engine: NiriLayoutEngine
        let workspaceId: WorkspaceDescriptor.ID
        let monitor: Monitor
        let firstToken: WindowToken
        let secondToken: WindowToken
        let firstColumn: NiriContainer
        let secondColumn: NiriContainer
    }

    private func makeMonitor(
        displayId: CGDirectDisplayID,
        frame: CGRect,
        visibleFrame: CGRect? = nil
    ) -> Monitor {
        Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: frame,
            visibleFrame: visibleFrame ?? frame,
            hasNotch: false,
            name: "Span invalidation"
        )
    }

    private func makeFixture(displayId: CGDirectDisplayID, frame: CGRect) throws -> Fixture {
        let monitor = makeMonitor(displayId: displayId, frame: frame)
        let engine = NiriLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        let firstToken = WindowToken(pid: Int32(displayId), windowId: 1)
        let secondToken = WindowToken(pid: Int32(displayId), windowId: 2)
        let firstNode = engine.addWindow(token: firstToken, to: workspaceId, afterSelection: nil)
        let secondNode = engine.addWindow(token: secondToken, to: workspaceId, afterSelection: firstNode.id)
        let firstColumn = try XCTUnwrap(engine.column(of: firstNode))
        let secondColumn = try XCTUnwrap(engine.column(of: secondNode))
        firstColumn.width = .proportion(0.5)
        secondColumn.width = .proportion(0.5)
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )
        return Fixture(
            engine: engine,
            workspaceId: workspaceId,
            monitor: monitor,
            firstToken: firstToken,
            secondToken: secondToken,
            firstColumn: firstColumn,
            secondColumn: secondColumn
        )
    }

    private func layout(_ fixture: Fixture, frame: CGRect) -> [WindowToken: CGRect] {
        var state = ViewportState()
        state.selectedNodeId = fixture.firstColumn.windowNodes.first?.id
        return fixture.engine.calculateLayout(
            state: state,
            workspaceId: fixture.workspaceId,
            monitorFrame: frame,
            gaps: (horizontal: 0, vertical: 0),
            orientation: .horizontal
        )
    }

    func testSameIdSizeChangeReResolvesColumnSpansOnNextLayout() throws {
        let initialFrame = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let fixture = try makeFixture(displayId: 974_001, frame: initialFrame)

        let initialFrames = layout(fixture, frame: initialFrame)
        XCTAssertEqual(try XCTUnwrap(initialFrames[fixture.firstToken]).width, 500)
        XCTAssertEqual(fixture.firstColumn.cachedWidth, 500)
        XCTAssertEqual(fixture.secondColumn.cachedWidth, 500)

        let resized = makeMonitor(displayId: 974_001, frame: CGRect(x: 0, y: 0, width: 1400, height: 600))
        fixture.engine.updateMonitors([resized])

        XCTAssertEqual(fixture.firstColumn.cachedWidth, 0)
        XCTAssertEqual(fixture.secondColumn.cachedWidth, 0)

        let resizedFrames = layout(fixture, frame: resized.visibleFrame)
        XCTAssertEqual(try XCTUnwrap(resizedFrames[fixture.firstToken]).width, 700)
        XCTAssertEqual(try XCTUnwrap(resizedFrames[fixture.secondToken]).width, 700)
        XCTAssertEqual(fixture.firstColumn.cachedWidth, 700)
        XCTAssertEqual(fixture.secondColumn.cachedWidth, 700)
    }

    func testVisibleFrameSizeChangeInvalidatesSpans() throws {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let fixture = try makeFixture(displayId: 974_002, frame: frame)
        _ = layout(fixture, frame: frame)
        XCTAssertEqual(fixture.firstColumn.cachedWidth, 500)

        let shrunk = makeMonitor(
            displayId: 974_002,
            frame: frame,
            visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 580)
        )
        fixture.engine.updateMonitors([shrunk])

        XCTAssertEqual(fixture.firstColumn.cachedWidth, 0)
        XCTAssertEqual(fixture.secondColumn.cachedWidth, 0)
    }

    func testOriginOnlyChangeKeepsSpans() throws {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let fixture = try makeFixture(displayId: 974_003, frame: frame)
        _ = layout(fixture, frame: frame)
        XCTAssertEqual(fixture.firstColumn.cachedWidth, 500)

        let moved = makeMonitor(displayId: 974_003, frame: CGRect(x: 300, y: 120, width: 1000, height: 600))
        fixture.engine.updateMonitors([moved])

        XCTAssertEqual(fixture.firstColumn.cachedWidth, 500)
        XCTAssertEqual(fixture.secondColumn.cachedWidth, 500)
    }

    func testOrientationChangeInvalidatesSpans() throws {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let fixture = try makeFixture(displayId: 974_004, frame: frame)
        _ = layout(fixture, frame: frame)
        XCTAssertEqual(fixture.firstColumn.cachedWidth, 500)

        fixture.engine.updateMonitors([fixture.monitor], orientations: [fixture.monitor.id: .vertical])

        XCTAssertEqual(fixture.firstColumn.cachedWidth, 0)
        XCTAssertEqual(fixture.secondColumn.cachedWidth, 0)
    }

    func testColumnWithInFlightWidthTargetIsNotCancelled() throws {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let fixture = try makeFixture(displayId: 974_005, frame: frame)
        _ = layout(fixture, frame: frame)
        fixture.firstColumn.cachedWidth = 321
        XCTAssertTrue(
            fixture.firstColumn.animateWidthTo(
                newWidth: 480,
                clock: nil,
                config: .niriWindowResize,
                animated: true
            )
        )
        let widthAnimation = try XCTUnwrap(fixture.firstColumn.widthAnimation)

        let resized = makeMonitor(displayId: 974_005, frame: CGRect(x: 0, y: 0, width: 1400, height: 600))
        fixture.engine.updateMonitors([resized])

        XCTAssertEqual(fixture.firstColumn.cachedWidth, 321)
        XCTAssertTrue(fixture.firstColumn.widthAnimation === widthAnimation)
        XCTAssertEqual(fixture.firstColumn.targetWidth, 480)
        XCTAssertEqual(fixture.secondColumn.cachedWidth, 0)
    }
}
