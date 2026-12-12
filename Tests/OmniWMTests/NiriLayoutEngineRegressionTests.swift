// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriLayoutEngineRegressionTests: XCTestCase {
    private let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)

    private func context(
        workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation = .horizontal,
        gaps: CGFloat = 8
    ) -> NiriInteractionContext {
        NiriInteractionContext(
            workspaceId: workspaceId,
            motion: .disabled,
            workingFrame: frame,
            gaps: gaps,
            orientation: orientation
        )
    }

    // W1-D01-LAYOUT-ENGINES-02
    func testSolveTabbedSanitizesNonFiniteInputs() {
        let nonFiniteWindows = [
            NiriAxisSolver.Input(
                weight: 1,
                minConstraint: .nan,
                maxConstraint: .infinity,
                hasMaxConstraint: true,
                isConstraintFixed: false,
                hasFixedValue: true,
                fixedValue: .infinity
            ),
            NiriAxisSolver.Input(
                weight: 1,
                minConstraint: .infinity,
                maxConstraint: .nan,
                hasMaxConstraint: true,
                isConstraintFixed: false,
                hasFixedValue: false,
                fixedValue: nil
            )
        ]

        let outputs = NiriAxisSolver.solveTabbed(windows: nonFiniteWindows, availableSpace: .nan)
        XCTAssertEqual(outputs.count, 2)
        for output in outputs {
            XCTAssertTrue(output.value.isFinite)
            XCTAssertGreaterThanOrEqual(output.value, NiriAxisSolver.minimumRenderableSpan)
        }

        let infiniteSpaceOutputs = NiriAxisSolver.solveTabbed(
            windows: [
                NiriAxisSolver.Input(
                    weight: 1,
                    minConstraint: 200,
                    maxConstraint: 0,
                    hasMaxConstraint: false,
                    isConstraintFixed: false,
                    hasFixedValue: false,
                    fixedValue: nil
                )
            ],
            availableSpace: .infinity
        )
        XCTAssertEqual(infiniteSpaceOutputs.first?.value, 200)
    }

    // W1-D01-LAYOUT-ENGINES-04
    func testAutoFitDoesNotSetManualColumnCountWhenOnlySingleColumnFits() {
        let engine = NiriLayoutEngine(visibleContainerCount: 2)
        engine.shrinkToFit = true
        let workspaceId = WorkspaceDescriptor.ID()
        let first = engine.addWindow(token: WindowToken(pid: 201, windowId: 1), to: workspaceId, afterSelection: nil)
        let second = engine.addWindow(
            token: WindowToken(pid: 201, windowId: 2),
            to: workspaceId,
            afterSelection: first.id
        )
        first.constraints = WindowSizeConstraints(
            minSize: CGSize(width: 900, height: 100),
            maxSize: .zero,
            isFixed: false
        )
        second.constraints = WindowSizeConstraints(
            minSize: CGSize(width: 900, height: 100),
            maxSize: .zero,
            isFixed: false
        )
        var state = ViewportState(selectedNodeId: first.id)
        let ctx = context(workspaceId: workspaceId, gaps: 8)
        let projected = engine.projectedColumns(in: workspaceId)
        engine.requestAutoFit(in: workspaceId)
        engine.autoFitIfRequested(context: ctx, projection: projected.span, state: &state)

        XCTAssertNil(engine.ensureState(for: workspaceId).manualWidthColumnCount)
    }

    // W1-D01-LAYOUT-ENGINES-07
    func testSwapWindowsAcrossWorkspacesPreservesWindowWidthHandlesDuplicatesAndSameColumn() throws {
        let engine = NiriLayoutEngine()
        let wsA = WorkspaceDescriptor.ID()
        let wsB = WorkspaceDescriptor.ID()
        let token1 = WindowToken(pid: 202, windowId: 1)
        let token2 = WindowToken(pid: 202, windowId: 2)

        let w1 = engine.addWindow(token: token1, to: wsA, afterSelection: nil)
        let w2 = engine.addWindow(token: token2, to: wsB, afterSelection: nil)
        _ = engine.addWindow(token: token2, to: wsA, afterSelection: nil) // stale duplicate in wsA
        w1.windowWidth = .fixed(320)
        w2.windowWidth = .fixed(540)

        var stateA = ViewportState(selectedNodeId: w1.id)
        var stateB = ViewportState(selectedNodeId: w2.id)
        engine.swapWindowsAcrossWorkspaces((w1, wsA), (w2, wsB), firstState: &stateA, secondState: &stateB)

        XCTAssertTrue(engine.findNode(for: token2, in: wsA) === w2)
        XCTAssertTrue(engine.findNode(for: token1, in: wsB) === w1)
        XCTAssertEqual(w2.windowWidth, .fixed(320))
        XCTAssertEqual(w1.windowWidth, .fixed(540))

        // Same-column swap preserves ordering and windowWidth without index shift.
        let w3 = engine.addWindow(token: WindowToken(pid: 202, windowId: 3), to: wsA, afterSelection: w2.id)
        let colA = try XCTUnwrap(engine.findColumn(containing: w2, in: wsA))
        w3.detach()
        colA.appendChild(w3)
        colA.displayMode = .tabbed
        colA.setActiveTileIdx(0)
        engine.updateTabbedColumnVisibility(column: colA)
        w2.windowWidth = .fixed(300)
        w3.windowWidth = .fixed(450)

        var stateA2 = stateA
        engine.swapWindowsAcrossWorkspaces((w3, wsA), (w2, wsA), firstState: &stateA, secondState: &stateA2)

        XCTAssertEqual(colA.windowNodes.map(\.token), [w3.token, w2.token])
        XCTAssertEqual(w3.windowWidth, .fixed(300))
        XCTAssertEqual(w2.windowWidth, .fixed(450))
        XCTAssertFalse(w3.isHiddenInTabbedMode)
        XCTAssertTrue(w2.isHiddenInTabbedMode)
    }

    // W1-D01-LAYOUT-ENGINES-08
    func testDetachingLastActiveColumnClampsSourceActiveColumnIndex() throws {
        let engine = NiriLayoutEngine()
        let sourceWs = WorkspaceDescriptor.ID()
        let targetWs = WorkspaceDescriptor.ID()
        let w1 = engine.addWindow(token: WindowToken(pid: 203, windowId: 1), to: sourceWs, afterSelection: nil)
        let w2 = engine.addWindow(token: WindowToken(pid: 203, windowId: 2), to: sourceWs, afterSelection: w1.id)
        let lastCol = try XCTUnwrap(engine.findColumn(containing: w2, in: sourceWs))

        var sourceState = ViewportState(activeColumnIndex: 1, selectedNodeId: w2.id)
        var targetState = ViewportState()
        XCTAssertNotNil(engine.moveColumnToWorkspace(
            lastCol,
            from: sourceWs,
            to: NiriWorkspaceDestination(workspaceId: targetWs, orientation: .horizontal),
            sourceState: &sourceState,
            targetState: &targetState
        ))
        XCTAssertEqual(sourceState.activeColumnIndex, 0)

        let w3 = engine.addWindow(token: WindowToken(pid: 203, windowId: 3), to: sourceWs, afterSelection: w1.id)
        let newLastCol = try XCTUnwrap(engine.findColumn(containing: w3, in: sourceWs))
        sourceState.activeColumnIndex = 1
        XCTAssertNotNil(engine.detachColumnForTransfer(newLastCol, from: sourceWs, sourceState: &sourceState))
        XCTAssertEqual(sourceState.activeColumnIndex, 0)

        let w4 = engine.addWindow(token: WindowToken(pid: 203, windowId: 4), to: sourceWs, afterSelection: w1.id)
        sourceState.activeColumnIndex = 1
        XCTAssertNotNil(engine.detachWindowForTransfer(w4, from: sourceWs, sourceState: &sourceState))
        XCTAssertEqual(sourceState.activeColumnIndex, 0)
    }

    // W1-D01-LAYOUT-ENGINES-18 & W1-D01-LAYOUT-ENGINES-19
    func testSwapAndStackUpdateTabbedVisibilityAndPreserveActiveTab() throws {
        let engine = NiriLayoutEngine()
        let ws = WorkspaceDescriptor.ID()
        let ctx = context(workspaceId: ws)
        var state = ViewportState()

        let a1 = engine.addWindow(token: WindowToken(pid: 204, windowId: 1), to: ws, afterSelection: nil)
        let a2 = engine.addWindow(token: WindowToken(pid: 204, windowId: 2), to: ws, afterSelection: a1.id)
        let b1 = engine.addWindow(token: WindowToken(pid: 204, windowId: 3), to: ws, afterSelection: a2.id)
        let b2 = engine.addWindow(token: WindowToken(pid: 204, windowId: 4), to: ws, afterSelection: b1.id)

        let colA = try XCTUnwrap(engine.findColumn(containing: a1, in: ws))
        let colB = try XCTUnwrap(engine.findColumn(containing: b1, in: ws))
        XCTAssertTrue(engine.stackWindow(a2, beside: a1, position: .after, in: ws))
        XCTAssertTrue(engine.stackWindow(b2, beside: b1, position: .after, in: ws))

        colA.displayMode = .tabbed
        colA.setActiveTileIdx(1) // a2 active, a1 hidden
        engine.updateTabbedColumnVisibility(column: colA)
        colB.displayMode = .tabbed
        colB.setActiveTileIdx(1) // b2 active, b1 hidden
        engine.updateTabbedColumnVisibility(column: colB)

        // Stack a1 (before active a2) into colB before b1 (before active b2):
        // colA active should remain a2 (now index 0), colB active should remain b2 (now index 2).
        XCTAssertTrue(engine.stackWindow(a1, beside: b1, position: .before, in: ws))
        XCTAssertEqual(colA.activeTileIdx, 0)
        XCTAssertFalse(a2.isHiddenInTabbedMode)
        XCTAssertEqual(colB.activeTileIdx, 2)
        XCTAssertTrue(a1.isHiddenInTabbedMode)
        XCTAssertTrue(b1.isHiddenInTabbedMode)
        XCTAssertFalse(b2.isHiddenInTabbedMode)

        // Swap hidden a1 (in tabbed colB) with visible a2 (in normal colA)
        colA.displayMode = .normal
        engine.updateTabbedColumnVisibility(column: colA)
        XCTAssertTrue(engine.swapWindowsByMove(
            sourceWindowId: a1.id,
            targetWindowId: a2.id,
            context: ctx,
            state: &state
        ))
        XCTAssertFalse(a1.isHiddenInTabbedMode)
        XCTAssertTrue(a2.isHiddenInTabbedMode)
        XCTAssertFalse(b2.isHiddenInTabbedMode)
    }

    // W1-D01-LAYOUT-ENGINES-16 & W1-D01-LAYOUT-ENGINES-17
    func testJoinHeldLiveTabsAndEndLiveColumnMoveRefreshVisibilityAndReleaseLandingState() throws {
        let engine = NiriLayoutEngine()
        let ws = WorkspaceDescriptor.ID()
        let ctx = context(workspaceId: ws)
        var state = ViewportState()

        let w1 = engine.addWindow(token: WindowToken(pid: 205, windowId: 1), to: ws, afterSelection: nil)
        let w2 = engine.addWindow(token: WindowToken(pid: 205, windowId: 2), to: ws, afterSelection: w1.id)
        let w3 = engine.addWindow(token: WindowToken(pid: 205, windowId: 3), to: ws, afterSelection: w2.id)
        let col1 = try XCTUnwrap(engine.findColumn(containing: w1, in: ws))
        let col2 = try XCTUnwrap(engine.findColumn(containing: w3, in: ws))
        XCTAssertTrue(engine.stackWindow(w2, beside: w1, position: .after, in: ws))
        col1.displayMode = .tabbed
        col1.setActiveTileIdx(0)
        engine.updateTabbedColumnVisibility(column: col1)
        let originalSizing = engine.containerSizingState(for: col1)
        _ = engine.calculateLayout(
            state: state,
            workspaceId: ws,
            monitorFrame: frame,
            gaps: (8, 8),
            orientation: .horizontal
        )

        XCTAssertTrue(engine.liveColumnMoveBegin(
            windowId: w1.id,
            windowToken: w1.token,
            context: ctx,
            state: &state
        ))
        var move = try XCTUnwrap(engine.liveColumnMove)
        let slot = LiveColumnMove.LandingSlot(columnId: col2.id, targetWindowId: w3.id, above: false)
        XCTAssertTrue(engine.placeLiveLanding(slot, move: &move, context: ctx, state: &state))
        engine.liveColumnMove = move
        XCTAssertTrue(col1.isLiveHomeSpot)

        // Simulate abrupt teardown via endLiveColumnMove (as in failed liveColumnMoveCancel)
        engine.endLiveColumnMove()
        XCTAssertNil(w1.deferredMinimumOrientation)
        XCTAssertNil(w1.liveSpanOverride)
        XCTAssertNil(w3.liveSpanOverride)
        XCTAssertFalse(w2.isHiddenInTabbedMode)
        XCTAssertFalse(col1.isLiveHomeSpot)
        XCTAssertEqual(engine.containerSizingState(for: col1), originalSizing)
    }

    // W1-D01-LAYOUT-ENGINES-21
    func testBeginManualPrimarySpanResizeUsesSettledHeightAndExcludesEmptyPlaceholders() throws {
        let engine = NiriLayoutEngine(visibleContainerCount: 3)
        let ws = WorkspaceDescriptor.ID()
        let w1 = engine.addWindow(token: WindowToken(pid: 206, windowId: 1), to: ws, afterSelection: nil)
        let w2 = engine.addWindow(token: WindowToken(pid: 206, windowId: 2), to: ws, afterSelection: w1.id)
        let col1 = try XCTUnwrap(engine.findColumn(containing: w1, in: ws))

        // Add an empty live-drop-space placeholder column
        let emptyPlaceholder = NiriContainer()
        emptyPlaceholder.isLiveDropSpace = true
        engine.root(for: ws)?.appendChild(emptyPlaceholder)

        col1.cachedHeight = 320
        col1.targetHeight = 500
        col1.heightAnimation = SpringAnimation(
            from: 320,
            to: 500,
            startTime: 0,
            config: .niriWindowMovement,
            displayRefreshRate: 60
        )
        col1.fittedHeight = 500

        engine.beginManualPrimarySpanResize(col1, in: ws, orientation: .vertical)

        XCTAssertEqual(col1.height, .fixed(500))
        XCTAssertNil(col1.fittedHeight)
        XCTAssertEqual(engine.ensureState(for: ws).manualHeightColumnCount, 2)
        XCTAssertNotNil(w2)
    }
}

extension NiriLayoutEngineRegressionTests {
    func testDetachWindowForTransferAdjustsActiveTabAndRefreshesVisibility() throws {
        let engine = NiriLayoutEngine()
        let ws = WorkspaceDescriptor.ID()

        let w1 = engine.addWindow(token: WindowToken(pid: 207, windowId: 1), to: ws, afterSelection: nil)
        let w2 = engine.addWindow(token: WindowToken(pid: 207, windowId: 2), to: ws, afterSelection: w1.id)
        let w3 = engine.addWindow(token: WindowToken(pid: 207, windowId: 3), to: ws, afterSelection: w2.id)
        let col = try XCTUnwrap(engine.findColumn(containing: w1, in: ws))
        XCTAssertTrue(engine.stackWindow(w2, beside: w1, position: .after, in: ws))
        XCTAssertTrue(engine.stackWindow(w3, beside: w2, position: .after, in: ws))
        col.displayMode = .tabbed
        col.setActiveTileIdx(1) // w2 active; w1 and w3 hidden
        engine.updateTabbedColumnVisibility(column: col)

        var state = ViewportState(selectedNodeId: w2.id)

        // Detach inactive tab before activeTileIdx: active tab stays w2 (now index 0).
        XCTAssertNotNil(engine.detachWindowForTransfer(w1, from: ws, sourceState: &state))
        XCTAssertEqual(col.windowNodes.map(\.token), [w2.token, w3.token])
        XCTAssertEqual(col.activeTileIdx, 0)
        XCTAssertFalse(w2.isHiddenInTabbedMode)
        XCTAssertTrue(w3.isHiddenInTabbedMode)

        // Detach active tab: remaining tab w3 becomes visible.
        XCTAssertNotNil(engine.detachWindowForTransfer(w2, from: ws, sourceState: &state))
        XCTAssertEqual(col.windowNodes.map(\.token), [w3.token])
        XCTAssertEqual(col.activeTileIdx, 0)
        XCTAssertFalse(w3.isHiddenInTabbedMode)
    }

    func testReplaceWindowInSlotRemovesStaleDuplicatesBeforeLookupAndOffsetsActiveTab() throws {
        let engine = NiriLayoutEngine()
        let ws = WorkspaceDescriptor.ID()
        let incomingTokenA = WindowToken(pid: 208, windowId: 10)
        let incomingTokenB = WindowToken(pid: 208, windowId: 11)

        // Case 1: stale duplicate in same column as partner (only remaining sibling).
        let partner1 = engine.addWindow(token: WindowToken(pid: 208, windowId: 1), to: ws, afterSelection: nil)
        let stale1 = engine.addWindow(token: incomingTokenA, to: ws, afterSelection: partner1.id)
        let col1 = try XCTUnwrap(engine.findColumn(containing: partner1, in: ws))
        XCTAssertTrue(engine.stackWindow(stale1, beside: partner1, position: .before, in: ws))

        let replacement1 = NiriWindow(token: incomingTokenA)
        var state = ViewportState(selectedNodeId: partner1.id)
        engine.replaceWindowInSlot(partner1, with: [replacement1], activeIndex: 0, in: ws, state: &state)

        XCTAssertTrue(col1.parent === engine.root(for: ws))
        XCTAssertEqual(col1.windowNodes.map(\.token), [incomingTokenA])
        XCTAssertTrue(engine.findNode(for: incomingTokenA, in: ws) === replacement1)

        // Case 2: multi-window incoming replacing partner at slotIndex > 0 offsets activeTileIdx by slotIndex.
        let sibling = engine.addWindow(
            token: WindowToken(pid: 208, windowId: 2),
            to: ws,
            afterSelection: replacement1.id
        )
        let partner2 = engine.addWindow(token: WindowToken(pid: 208, windowId: 3), to: ws, afterSelection: sibling.id)
        let col2 = try XCTUnwrap(engine.findColumn(containing: sibling, in: ws))
        XCTAssertTrue(engine.stackWindow(partner2, beside: sibling, position: .after, in: ws))

        let incomingA = NiriWindow(token: WindowToken(pid: 208, windowId: 12))
        let incomingB = NiriWindow(token: incomingTokenB)
        engine.replaceWindowInSlot(partner2, with: [incomingA, incomingB], activeIndex: 1, in: ws, state: &state)

        XCTAssertEqual(col2.windowNodes.map(\.token), [sibling.token, incomingA.token, incomingB.token])
        XCTAssertEqual(col2.displayMode, .tabbed)
        XCTAssertEqual(col2.activeTileIdx, 2)
        XCTAssertTrue(sibling.isHiddenInTabbedMode)
        XCTAssertTrue(incomingA.isHiddenInTabbedMode)
        XCTAssertFalse(incomingB.isHiddenInTabbedMode)
        XCTAssertEqual(state.selectedNodeId, incomingB.id)
    }
}
