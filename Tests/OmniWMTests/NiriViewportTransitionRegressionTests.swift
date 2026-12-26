// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriViewportTransitionRegressionTests: XCTestCase {
    func testActiveColumnRemovalWithActivatePrevColumnOnRemovalDoesNotCorruptRebaseDelta() {
        var fixture = makeNiriStripFixture(
            spans: [400, 600, 600],
            activeIndex: 1,
            viewportWidth: 1000,
            gap: 10,
            centerMode: .never
        )
        fixture.state.viewOffset = 100
        fixture.state.activatePrevColumnOnRemoval = -500

        let previousState = fixture.state
        let context = makeNiriStripContext(fixture, motion: .enabled)
        _ = fixture.engine.removeWindows(
            [fixture.tokens[1]],
            context: context,
            state: &fixture.state,
            selectedNodeId: fixture.state.selectedNodeId,
            removedNodeIds: []
        )

        XCTAssertEqual(fixture.state.activeColumnIndex, 0)
        XCTAssertEqual(fixture.state.viewOffset, -10, accuracy: 0.5)
        XCTAssertEqual(fixture.state.offsetTransition.rebaseDelta, 410, accuracy: 0.5)
        XCTAssertTrue(fixture.state.hasPendingOffsetAnimation)

        let driver = AnimationDriver()
        let commitTime: TimeInterval = 200
        let planned = driver.plannedRenderOffset(
            in: fixture.workspaceId,
            localState: fixture.state,
            storeOffset: previousState.viewOffset,
            at: commitTime
        )
        XCTAssertEqual(planned, 510, accuracy: 0.5)

        driver.reconcileViewportCommit(
            workspaceId: fixture.workspaceId,
            previous: previousState,
            next: fixture.state,
            transition: fixture.state.offsetTransition,
            at: commitTime
        )
        let frame0 = driver.liveViewOffset(
            in: fixture.workspaceId,
            semanticOffset: fixture.state.viewOffset,
            at: commitTime
        )
        XCTAssertEqual(frame0 ?? .nan, 510, accuracy: 0.5)
    }

    func testTransferringTheActiveColumnRebasesTheSourceStrip() throws {
        for wholeColumn in [false, true] {
            for (activeIndex, delta) in [(1, CGFloat(410)), (2, CGFloat(610))] {
                var fixture = makeNiriStripFixture(spans: [400, 600, 600], activeIndex: activeIndex)
                fixture.state.viewOffset = -200
                let columns = fixture.engine.columns(in: fixture.workspaceId)

                try transferColumn(at: activeIndex, wholeColumn: wholeColumn, in: &fixture)

                let state = fixture.state
                XCTAssertEqual(state.activeColumnIndex, activeIndex - 1)
                XCTAssertEqual(state.selectedNodeId, columns[activeIndex - 1].windowNodes.first?.id)
                XCTAssertEqual(state.offsetTransition.rebaseDelta, delta, accuracy: 0.5)
                XCTAssertTrue(state.hasPendingOffsetAnimation)
                let planned = AnimationDriver().plannedRenderOffset(
                    in: fixture.workspaceId, localState: state, storeOffset: -200, at: 200
                )
                XCTAssertEqual(planned, delta - 200, accuracy: 0.5)
                XCTAssertFalse(columns[0].hasMoveAnimationRunning)
                XCTAssertEqual(columns[2].hasMoveAnimationRunning, activeIndex == 1)
            }
        }
    }

    func testTransferringAColumnBeforeTheActiveOneKeepsTheViewOffset() throws {
        for wholeColumn in [false, true] {
            var fixture = makeNiriStripFixture(spans: [400, 600, 600], activeIndex: 2)
            fixture.state.viewOffset = -200
            let selection = fixture.state.selectedNodeId

            try transferColumn(at: 0, wholeColumn: wholeColumn, in: &fixture)

            XCTAssertEqual(fixture.state.activeColumnIndex, 1)
            XCTAssertEqual(fixture.state.selectedNodeId, selection)
            XCTAssertEqual(fixture.state.viewOffset, -200)
            XCTAssertEqual(fixture.state.offsetTransition.rebaseDelta, 0)
            XCTAssertFalse(fixture.state.hasPendingOffsetAnimation)
        }
    }

    private func transferColumn(at index: Int, wholeColumn: Bool, in fixture: inout NiriStripFixture) throws {
        let column = fixture.engine.columns(in: fixture.workspaceId)[index]
        let window = try XCTUnwrap(column.windowNodes.first)
        let target = WorkspaceDescriptor.ID()
        let context = makeNiriStripContext(fixture)
        var targetState = ViewportState()
        let result = if wholeColumn {
            fixture.engine.moveColumnToWorkspace(
                column,
                from: fixture.workspaceId,
                to: NiriWorkspaceDestination(workspaceId: target, orientation: .horizontal),
                sourceState: &fixture.state,
                targetState: &targetState,
                sourceContext: context
            )
        } else {
            fixture.engine.moveWindowToWorkspace(
                window,
                from: fixture.workspaceId,
                to: target,
                sourceState: &fixture.state,
                targetState: &targetState,
                sourceContext: context
            )
        }
        XCTAssertEqual(result?.movedToken, window.token)
    }

    func testMovesWithoutAPlacementLandAfterTheTargetSelection() throws {
        for wholeColumn in [false, true] {
            var fixture = makeNiriStripFixture(spans: [400, 600, 600], activeIndex: 0)
            let columns = fixture.engine.columns(in: fixture.workspaceId)

            try receiveWindow(11, wholeColumn: wholeColumn, in: &fixture)

            XCTAssertEqual(windowOrder(in: fixture), [1, 11, 2, 3])
            XCTAssertEqual(fixture.state.activeColumnIndex, 0)
            XCTAssertFalse(columns[0].hasMoveAnimationRunning)
            XCTAssertTrue(columns[1].hasMoveAnimationRunning)
            XCTAssertTrue(columns[2].hasMoveAnimationRunning)

            try receiveWindow(12, wholeColumn: wholeColumn, in: &fixture)
            XCTAssertEqual(windowOrder(in: fixture), [1, 11, 12, 2, 3])
        }
    }

    func testAMoveBeforeTheActiveColumnKeepsThatColumnActive() throws {
        for wholeColumn in [false, true] {
            var fixture = makeNiriStripFixture(spans: [400, 600, 600], activeIndex: 2)
            let columns = fixture.engine.columns(in: fixture.workspaceId)
            fixture.state.selectedNodeId = columns[0].windowNodes.first?.id

            try receiveWindow(11, wholeColumn: wholeColumn, animates: false, in: &fixture)

            XCTAssertEqual(windowOrder(in: fixture), [1, 11, 2, 3])
            XCTAssertEqual(fixture.state.activeColumnIndex, 3)
            XCTAssertFalse(columns.contains(where: \.hasMoveAnimationRunning))
        }
    }

    func testAMoveWithoutATargetSelectionLandsAfterTheActiveColumn() throws {
        for wholeColumn in [false, true] {
            var fixture = makeNiriStripFixture(spans: [400, 600, 600], activeIndex: 1)
            fixture.state.selectedNodeId = nil

            try receiveWindow(11, wholeColumn: wholeColumn, in: &fixture)

            XCTAssertEqual(windowOrder(in: fixture), [1, 2, 11, 3])
            XCTAssertEqual(fixture.state.activeColumnIndex, 1)
        }
    }

    func testAMoveWithAPlacementIgnoresTheTargetSelection() throws {
        for (placement, order) in [
            (NiriColumnPlacement.append, [1, 2, 3, 11]),
            (NiriColumnPlacement.position(0), [11, 1, 2, 3])
        ] {
            var fixture = makeNiriStripFixture(spans: [400, 600, 600], activeIndex: 1)

            try receiveWindow(11, placement: placement, in: &fixture)

            XCTAssertEqual(windowOrder(in: fixture), order)
            XCTAssertEqual(fixture.state.activeColumnIndex, 1)
        }
    }

    private func windowOrder(in fixture: NiriStripFixture) -> [Int] {
        fixture.engine.columns(in: fixture.workspaceId).flatMap(\.windowNodes).map(\.token.windowId)
    }

    private func receiveWindow(
        _ windowId: Int,
        wholeColumn: Bool = false,
        placement: NiriColumnPlacement? = nil,
        animates: Bool = true,
        in fixture: inout NiriStripFixture
    ) throws {
        let engine = fixture.engine
        let source = WorkspaceDescriptor.ID()
        let token = WindowToken(pid: 77_100, windowId: windowId)
        let window = engine.addWindow(token: token, to: source, afterSelection: nil)
        let column = try XCTUnwrap(engine.findColumn(containing: window, in: source))
        let context = animates ? makeNiriStripContext(fixture) : nil
        var sourceState = ViewportState()
        sourceState.selectedNodeId = window.id
        let result = if wholeColumn {
            engine.moveColumnToWorkspace(
                column,
                from: source,
                to: NiriWorkspaceDestination(workspaceId: fixture.workspaceId, orientation: .horizontal),
                sourceState: &sourceState,
                targetState: &fixture.state,
                targetContext: context
            )
        } else {
            engine.moveWindowToWorkspace(
                window,
                from: source,
                to: fixture.workspaceId,
                placement: placement,
                sourceState: &sourceState,
                targetState: &fixture.state,
                targetContext: context
            )
        }
        XCTAssertEqual(result?.movedToken, token)
        XCTAssertEqual(fixture.state.selectedNodeId, window.id)
    }

    func testJumpOffsetDoesNotAccumulateIntoRebaseDelta() {
        var state = ViewportState()
        state.viewOffset = 100
        state.rebaseOffset(by: 50)
        XCTAssertEqual(state.offsetTransition.rebaseDelta, 50)

        state.jumpOffset(to: -200)
        XCTAssertEqual(state.viewOffset, -200)
        XCTAssertEqual(state.offsetTransition.kind, .jump)
        XCTAssertEqual(state.offsetTransition.rebaseDelta, 50)
    }

    func testOffsetViewportKeepsTheCoordinateShiftForALaterSpring() {
        var state = ViewportState()
        state.viewOffset = 100

        state.offsetViewport(by: -30)
        XCTAssertEqual(state.viewOffset, 70)
        XCTAssertEqual(state.offsetTransition.kind, .jump)
        XCTAssertEqual(state.offsetTransition.rebaseDelta, -30)

        state.springOffset(to: 0)
        let planned = AnimationDriver().plannedRenderOffset(
            in: WorkspaceDescriptor.ID(),
            localState: state,
            storeOffset: 100,
            at: 300
        )
        XCTAssertEqual(planned, 70)
    }

    func testMovingColumnPastUnequalNeighbourKeepsWorldViewportContinuous() {
        var fixture = makeNiriStripFixture(spans: [300, 500, 400], activeIndex: 1)
        fixture.state.viewOffset = 50
        let previousState = fixture.state
        let column = fixture.engine.columns(in: fixture.workspaceId)[1]

        let context = makeNiriStripContext(fixture, motion: .enabled)
        let moved = fixture.engine.moveColumn(
            column,
            direction: .left,
            context: context,
            state: &fixture.state
        )

        XCTAssertTrue(moved)
        XCTAssertEqual(fixture.state.activeColumnIndex, 0)
        XCTAssertEqual(fixture.state.viewOffset, -10, accuracy: 0.5)
        XCTAssertTrue(fixture.state.hasPendingOffsetAnimation)
        XCTAssertEqual(fixture.state.offsetTransition.rebaseDelta, 310, accuracy: 0.5)
        let planned = AnimationDriver().plannedRenderOffset(
            in: fixture.workspaceId,
            localState: fixture.state,
            storeOffset: previousState.viewOffset,
            at: 300
        )
        XCTAssertEqual(planned, 360, accuracy: 0.5)
    }
}

@MainActor
final class NiriConsumeViewportRebaseTests: XCTestCase {
    func testConsumeSingleWindowColumnLeftOfActiveDoesNotDoubleRebaseViewport() {
        var fixture = makeNiriStripFixture(
            spans: [400, 400, 400, 400],
            activeIndex: 2,
            viewportWidth: 1000,
            gap: 10,
            centerMode: .never
        )
        fixture.state.viewOffset = 50
        let previousState = fixture.state

        let cols = fixture.engine.columns(in: fixture.workspaceId)
        let sourceWindow = cols[0].windowNodes[0]
        let targetColumn = cols[1]

        let context = makeNiriStripContext(fixture, motion: .enabled)
        let consumed = fixture.engine.consumeWindow(
            sourceWindow,
            into: targetColumn,
            enteringFrom: .right,
            context: context,
            state: &fixture.state
        )

        XCTAssertTrue(consumed)
        XCTAssertEqual(fixture.state.activeColumnIndex, 0)
        XCTAssertEqual(fixture.state.offsetTransition.rebaseDelta, 820, accuracy: 0.5)

        let driver = AnimationDriver()
        let commitTime: TimeInterval = 300
        let planned = driver.plannedRenderOffset(
            in: fixture.workspaceId,
            localState: fixture.state,
            storeOffset: previousState.viewOffset,
            at: commitTime
        )
        XCTAssertEqual(planned, 870, accuracy: 0.5)
    }

    func testConsumeActiveSingleWindowColumnRightwardKeepsWorldViewportContinuous() {
        var fixture = makeNiriStripFixture(
            spans: [400, 400, 400],
            activeIndex: 0,
            viewportWidth: 1000,
            gap: 10,
            centerMode: .never
        )
        fixture.state.viewOffset = 20
        let previousState = fixture.state

        let cols = fixture.engine.columns(in: fixture.workspaceId)
        let sourceWindow = cols[0].windowNodes[0]
        let targetColumn = cols[1]

        let context = makeNiriStripContext(fixture, motion: .enabled)
        let consumed = fixture.engine.consumeWindow(
            sourceWindow,
            into: targetColumn,
            enteringFrom: .right,
            context: context,
            state: &fixture.state
        )

        XCTAssertTrue(consumed)
        XCTAssertEqual(fixture.state.activeColumnIndex, 0)
        XCTAssertEqual(fixture.state.offsetTransition.rebaseDelta, 0, accuracy: 0.5)
        let driver = AnimationDriver()
        let planned = driver.plannedRenderOffset(
            in: fixture.workspaceId,
            localState: fixture.state,
            storeOffset: previousState.viewOffset,
            at: 300
        )
        XCTAssertEqual(planned, 20, accuracy: 0.5)
    }

    func testConsumeLastActiveSingleWindowColumnLeftwardKeepsWorldViewportContinuous() {
        var fixture = makeNiriStripFixture(
            spans: [400, 400, 400],
            activeIndex: 2,
            viewportWidth: 1000,
            gap: 10,
            centerMode: .never
        )
        fixture.state.viewOffset = -200
        let previousState = fixture.state

        let cols = fixture.engine.columns(in: fixture.workspaceId)
        let sourceWindow = cols[2].windowNodes[0]
        let targetColumn = cols[1]

        let context = makeNiriStripContext(fixture, motion: .enabled)
        let consumed = fixture.engine.consumeWindow(
            sourceWindow,
            into: targetColumn,
            enteringFrom: .left,
            context: context,
            state: &fixture.state
        )

        XCTAssertTrue(consumed)
        XCTAssertEqual(fixture.state.activeColumnIndex, 1)
        XCTAssertEqual(fixture.state.offsetTransition.rebaseDelta, 410, accuracy: 0.5)
        let driver = AnimationDriver()
        let planned = driver.plannedRenderOffset(
            in: fixture.workspaceId,
            localState: fixture.state,
            storeOffset: previousState.viewOffset,
            at: 300
        )
        XCTAssertEqual(planned, 210, accuracy: 0.5)
    }

    func testConsumeColumnLeftOfActiveWithSynchronousFitExpansionDoesNotCorruptRebaseWithResizeDelta() {
        var fixture = makeNiriStripFixture(
            spans: [300, 300, 300],
            activeIndex: 2,
            viewportWidth: 1000,
            gap: 10,
            centerMode: .never,
            visibleContainerCount: 3
        )
        fixture.engine.policies = NiriStripPolicies(fitsVisibleContainerCount: true)
        fixture.state.viewOffset = -630

        let cols = fixture.engine.columns(in: fixture.workspaceId)
        let sourceWindow = cols[0].windowNodes[0]
        let targetColumn = cols[1]

        let context = makeNiriStripContext(fixture, motion: .disabled)
        let consumed = fixture.engine.consumeWindow(
            sourceWindow,
            into: targetColumn,
            enteringFrom: .right,
            context: context,
            state: &fixture.state
        )

        XCTAssertTrue(consumed)
        XCTAssertEqual(targetColumn.cachedWidth, 485, accuracy: 0.5)
        XCTAssertEqual(fixture.state.activeColumnIndex, 0)
        XCTAssertEqual(fixture.state.viewOffset, -10, accuracy: 0.5)
        XCTAssertEqual(fixture.state.offsetTransition.rebaseDelta, 620, accuracy: 0.5)
        XCTAssertNil(fixture.state.offsetTransition.kind)
    }
}
