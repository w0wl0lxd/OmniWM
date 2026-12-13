// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class DwindleLayoutEngineRegressionTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let start = CGPoint(x: 500, y: 400)

    // W1-D01-LAYOUT-ENGINES-10
    func testIncrementalOppositeEdgeMergeDoesNotFreezeNonCenteredResize() {
        let engine = DwindleLayoutEngine()
        let workspace = WorkspaceDescriptor.ID()
        let left = WindowToken(pid: 101, windowId: 1)
        let middle = WindowToken(pid: 101, windowId: 2)
        let right = WindowToken(pid: 101, windowId: 3)

        _ = engine.addWindow(token: left, to: workspace, activeWindowFrame: nil)
        _ = engine.addWindow(token: middle, to: workspace, activeWindowFrame: nil)
        _ = engine.addWindow(token: right, to: workspace, activeWindowFrame: nil)
        _ = engine.calculateLayout(for: workspace, screen: screen)

        XCTAssertTrue(engine.interactiveResizeBegin(
            token: middle,
            edges: [.left],
            startLocation: start,
            in: workspace,
            innerGap: engine.settings.innerGap,
            allowsCentered: false
        ))
        let controllingSplit = engine.root(for: workspace)
        let initialRatio = controllingSplit?.splitRatio ?? 0

        XCTAssertTrue(engine.interactiveResizeUpdate(
            currentLocation: CGPoint(x: start.x + 100, y: start.y),
            edges: [.right]
        ))
        XCTAssertNotEqual(controllingSplit?.splitRatio, initialRatio)
        XCTAssertTrue(engine.interactiveResizeUpdate(
            currentLocation: CGPoint(x: start.x + 150, y: start.y)
        ))
        XCTAssertTrue(engine.interactiveResizeEnd())
    }

    // W1-D01-LAYOUT-ENGINES-11
    func testCenteredResizeWithZeroRatioSplitDoesNotProduceNaNOrHang() throws {
        let engine = DwindleLayoutEngine()
        let workspace = WorkspaceDescriptor.ID()
        let left = WindowToken(pid: 102, windowId: 1)
        let target = WindowToken(pid: 102, windowId: 2)
        let right = WindowToken(pid: 102, windowId: 3)

        _ = engine.addWindow(token: left, to: workspace, activeWindowFrame: nil)
        engine.setPreselection(.right, in: workspace)
        _ = engine.addWindow(token: target, to: workspace, activeWindowFrame: nil)
        engine.setPreselection(.right, in: workspace)
        _ = engine.addWindow(token: right, to: workspace, activeWindowFrame: nil)

        let outer = try XCTUnwrap(engine.root(for: workspace))
        let inner = try XCTUnwrap(engine.findNode(for: target, in: workspace)?.parent)
        outer.kind = .split(orientation: .horizontal, ratio: 2.0)
        inner.kind = .split(orientation: .horizontal, ratio: 0.0)
        _ = engine.calculateLayout(for: workspace, screen: screen)

        XCTAssertTrue(engine.interactiveResizeBegin(
            token: target,
            edges: [.left, .right],
            startLocation: start,
            in: workspace,
            innerGap: 0,
            edgePolicy: .exact,
            allowsCentered: true
        ))

        _ = engine.interactiveResizeUpdate(currentLocation: CGPoint(x: start.x + 250, y: start.y))
        XCTAssertTrue(outer.splitRatio?.isFinite == true)
        XCTAssertTrue(inner.splitRatio?.isFinite == true)
        if let outerRatio = outer.splitRatio {
            XCTAssertTrue(DwindleSettings.physicalRatios.contains(outerRatio))
        }
        if let innerRatio = inner.splitRatio {
            XCTAssertTrue(DwindleSettings.physicalRatios.contains(innerRatio))
        }
        engine.clearInteractiveResize()
    }

    // W1-D01-LAYOUT-ENGINES-12
    func testRestoreInitialPlacementsRejectsMismatchedSplitSteps() throws {
        let engine = DwindleLayoutEngine()
        let workspace = WorkspaceDescriptor.ID()
        let first = WindowToken(pid: 103, windowId: 1)
        let second = WindowToken(pid: 103, windowId: 2)
        let third = WindowToken(pid: 103, windowId: 3)

        let firstLeaf = engine.addWindow(token: first, to: workspace, activeWindowFrame: nil)
        _ = engine.addWindow(token: second, to: workspace, activeWindowFrame: nil)
        let root = try XCTUnwrap(engine.root(for: workspace))
        root.edgeExpansion = DwindleEdgeExpansion(
            leafId: firstLeaf.id, childId: firstLeaf.id, edge: .right, originalRatio: 1.0, expandedRatio: 1.9
        )

        let mismatchedOrientation: [WindowToken: PersistedDwindlePlacement] = [
            first: placement([split(.horizontal, 1.0, 0)]),
            second: placement([split(.vertical, 1.0, 1)]),
            third: placement([split(.horizontal, 1.0, 1)])
        ]
        XCTAssertFalse(
            engine.restoreInitialPlacements(mismatchedOrientation, matching: [first, second, third], in: workspace)
        )
        XCTAssertNotNil(root.edgeExpansion)

        let resizedSplitRatio: [WindowToken: PersistedDwindlePlacement] = [
            first: placement([split(.horizontal, 1.3, 0)]),
            second: placement([split(.horizontal, 1.3, 1)]),
            third: placement([split(.horizontal, 1.0, 0)])
        ]
        XCTAssertTrue(
            engine.restoreInitialPlacements(resizedSplitRatio, matching: [first, second, third], in: workspace)
        )
        XCTAssertEqual(engine.root(for: workspace)?.splitRatio, 1.3)
        XCTAssertIdentical(
            engine.findNode(for: first, in: workspace),
            engine.findNode(for: third, in: workspace)
        )
    }

    // W1-D01-LAYOUT-ENGINES-12
    func testRestoreInitialPlacementsClearsRootEdgeExpansion() throws {
        let engine = DwindleLayoutEngine()
        let workspace = WorkspaceDescriptor.ID()
        let first = WindowToken(pid: 104, windowId: 1)
        let second = WindowToken(pid: 104, windowId: 2)
        let third = WindowToken(pid: 104, windowId: 3)

        let firstLeaf = engine.addWindow(token: first, to: workspace, activeWindowFrame: nil)
        _ = engine.addWindow(token: second, to: workspace, activeWindowFrame: nil)
        let root = try XCTUnwrap(engine.root(for: workspace))
        root.edgeExpansion = DwindleEdgeExpansion(
            leafId: firstLeaf.id, childId: firstLeaf.id, edge: .right, originalRatio: 1.0, expandedRatio: 1.9
        )

        let valid: [WindowToken: PersistedDwindlePlacement] = [
            first: placement([split(.horizontal, 1.0, 0)]),
            second: placement([split(.horizontal, 1.0, 1), split(.vertical, 1.2, 0)]),
            third: placement([split(.horizontal, 1.0, 1), split(.vertical, 1.2, 1)])
        ]
        XCTAssertTrue(engine.restoreInitialPlacements(valid, matching: [first, second, third], in: workspace))
        XCTAssertNil(root.edgeExpansion)
    }

    private func split(
        _ orientation: DwindleOrientation,
        _ ratio: CGFloat,
        _ childIndex: Int
    ) -> PersistedDwindleSplitStep {
        PersistedDwindleSplitStep(orientation: orientation, ratio: ratio, childIndex: childIndex)
    }

    private func placement(_ steps: [PersistedDwindleSplitStep]) -> PersistedDwindlePlacement {
        PersistedDwindlePlacement(steps: steps, memberIndex: 0, isActiveMember: true)
    }
}
