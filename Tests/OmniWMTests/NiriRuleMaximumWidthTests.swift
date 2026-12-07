// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class NiriRuleMaximumWidthTests: XCTestCase {
    private let workingFrame = CGRect(x: 0, y: 0, width: 1200, height: 800)
    private let gaps: CGFloat = 12
    private let token = WindowToken(pid: 1, windowId: 1)

    private struct Scene {
        let engine: NiriLayoutEngine
        let workspaceId: WorkspaceDescriptor.ID
        let column: NiriContainer
    }

    // A single-window engine whose window has the constraints that a rule maximum of 1000 produces.
    private func makeScene() -> Scene {
        let engine = NiriLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
        var constraints = WindowSizeConstraints.unconstrained
        ManagedWindowRuleEffects(maxWidth: 1000).apply(to: &constraints)
        engine.updateWindowConstraints(for: token, constraints: constraints, in: workspaceId, motion: .disabled)
        return Scene(engine: engine, workspaceId: workspaceId, column: engine.columns(in: workspaceId)[0])
    }

    func testProportionColumnClampsToARuleMaximumWidth() {
        let column = makeScene().column
        column.width = .proportion(0.9)

        XCTAssertGreaterThan((workingFrame.width - gaps) * 0.9 - gaps, 1000)
        XCTAssertEqual(
            column.resolvedPrimarySpan(
                column.width, orientation: .horizontal, availableSpace: workingFrame.width, gaps: gaps
            ),
            1000
        )
    }

    func testFullWidthColumnClampsToARuleMaximumWidth() throws {
        let scene = makeScene()
        let (engine, workspaceId, column) = (scene.engine, scene.workspaceId, scene.column)
        engine.singleWindowFit = SingleWindowFit(mode: .containerPrimarySpan)
        engine.applyContainerSizingState(engine.initialMaximizedContainerSizingState(in: workspaceId), to: column)
        XCTAssertTrue(column.isFullWidth)
        var state = ViewportState()
        state.selectedNodeId = column.windowNodes.first?.id

        let frame = try XCTUnwrap(
            engine.calculateLayout(
                state: state,
                workspaceId: workspaceId,
                monitorFrame: workingFrame,
                gaps: (horizontal: gaps, vertical: gaps),
                orientation: .horizontal
            )[token]
        )

        XCTAssertEqual(
            column.resolvedPrimarySpan(
                .proportion(1), orientation: .horizontal, availableSpace: workingFrame.width, gaps: gaps
            ),
            1000
        )
        XCTAssertEqual(frame.width, 1000)
    }
}
