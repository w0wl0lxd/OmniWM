// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class NiriViewportTransitionRegressionTests: XCTestCase {
    private struct StripFixture {
        let engine: NiriLayoutEngine
        let workspaceId: WorkspaceDescriptor.ID
        let tokens: [WindowToken]
        let workingFrame: CGRect
        let gap: CGFloat
        var state: ViewportState
    }

    private func makeHorizontalFixture(
        spans: [CGFloat],
        activeIndex: Int,
        viewportWidth: CGFloat = 1000,
        height: CGFloat = 800,
        gap: CGFloat = 10,
        centerMode: CenterFocusedColumn = .never
    ) -> StripFixture {
        let engine = NiriLayoutEngine()
        engine.updateConfiguration(centerFocusedColumn: centerMode)
        let workspaceId = WorkspaceDescriptor.ID()
        let workingFrame = CGRect(x: 0, y: 0, width: viewportWidth, height: height)
        let monitor = Monitor(
            id: Monitor.ID(displayId: 77_100),
            displayId: 77_100,
            frame: workingFrame,
            visibleFrame: workingFrame,
            hasNotch: false,
            name: "Niri transition test"
        )
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )

        var tokens: [WindowToken] = []
        for index in spans.indices {
            let token = WindowToken(pid: 77_100, windowId: index + 1)
            _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
            tokens.append(token)
        }

        let columns = engine.columns(in: workspaceId)
        for (column, span) in zip(columns, spans) {
            column.width = .fixed(span)
            column.cachedWidth = span
        }

        var state = ViewportState()
        state.activeColumnIndex = activeIndex
        state.selectedNodeId = columns[activeIndex].windowNodes.first?.id
        state.viewOffset = 0

        return StripFixture(
            engine: engine,
            workspaceId: workspaceId,
            tokens: tokens,
            workingFrame: workingFrame,
            gap: gap,
            state: state
        )
    }

    private func makeContext(
        _ fixture: StripFixture,
        motion: MotionSnapshot = .enabled
    ) -> NiriInteractionContext {
        NiriInteractionContext(
            workspaceId: fixture.workspaceId,
            motion: motion,
            workingFrame: fixture.workingFrame,
            gaps: fixture.gap,
            orientation: .horizontal
        )
    }

    // MARK: - MoveAnimation & Interrupted Column/Window Moves

    func testInterruptedMoveAnimationNearCompletionRestartsFreshSpringInsteadOfSnapping() throws {
        let fixture = makeHorizontalFixture(spans: [300, 300, 300, 300], activeIndex: 0, gap: 10)
        let now = CACurrentMediaTime()
        let config = SpringConfig.niriWindowMovement
        let probeSpring = SpringAnimation(from: 1, to: 0, startTime: 0, config: config)
        let nearCompletionStart = now - probeSpring.duration + 0.001

        let trailingColumn = fixture.engine.columns(in: fixture.workspaceId)[3]
        let expiringSpring = SpringAnimation(
            from: 1,
            to: 0,
            startTime: nearCompletionStart,
            config: config
        )
        trailingColumn.animateMoveFrom(
            displacement: CGPoint(x: 310, y: 0),
            clock: nil,
            config: config,
            animated: true
        )
        trailingColumn.moveAnimation = MoveAnimation(animation: expiringSpring, fromOffset: 310)
        let valueBeforeInterrupt = expiringSpring.value(at: now)
        XCTAssertGreaterThan(valueBeforeInterrupt, 0.0005)

        let context = makeContext(fixture, motion: .enabled)
        fixture.engine.animateColumnsAroundRemoval(
            columns: fixture.engine.columns(in: fixture.workspaceId),
            removedIdx: 1,
            activeIdx: 0,
            offset: 310,
            context: context
        )

        let restarted = try XCTUnwrap(trailingColumn.moveAnimation)
        let start = restarted.animation.startTime
        XCTAssertGreaterThan(start, nearCompletionStart)
        XCTAssertEqual(
            restarted.fromOffset,
            310 + 310 * CGFloat(expiringSpring.value(at: start)),
            accuracy: 1.0
        )
        let afterOldExpiry = max(start, nearCompletionStart + probeSpring.duration) + 0.016
        XCTAssertFalse(restarted.isComplete(at: afterOldExpiry))
        XCTAssertGreaterThan(abs(restarted.currentOffset(at: afterOldExpiry)), 100)
    }

    func testInterruptedMoveAnimationAfterExpiryStillAnimatesNewShift() throws {
        let fixture = makeHorizontalFixture(spans: [300, 300, 300], activeIndex: 0, gap: 10)
        let now = CACurrentMediaTime()
        let config = SpringConfig.niriWindowMovement
        let expiredSpring = SpringAnimation(from: 1, to: 0, startTime: now - 10, config: config)
        XCTAssertTrue(expiredSpring.isComplete(at: now))

        let trailingColumn = fixture.engine.columns(in: fixture.workspaceId)[2]
        trailingColumn.animateMoveFrom(
            displacement: CGPoint(x: 310, y: 0),
            clock: nil,
            config: config,
            animated: true
        )
        trailingColumn.moveAnimation = MoveAnimation(animation: expiredSpring, fromOffset: 310)

        let context = makeContext(fixture, motion: .enabled)
        fixture.engine.animateColumnsForAddition(
            columnIndex: 1,
            context: context,
            state: fixture.state
        )

        let restarted = try XCTUnwrap(trailingColumn.moveAnimation)
        let start = restarted.animation.startTime
        XCTAssertFalse(restarted.isComplete(at: start + 0.016))
        XCTAssertEqual(restarted.fromOffset, -310, accuracy: 0.5)
        XCTAssertEqual(trailingColumn.renderOffset(at: start).x, -310, accuracy: 0.5)
    }

    func testMoveAnimationVelocityPreservesPhysicalVelocityAcrossSignReversal() throws {
        let now = CACurrentMediaTime()
        let config = SpringConfig.niriWindowMovement
        let column = NiriContainer()
        column.animateMoveFrom(
            displacement: CGPoint(x: 400, y: 0),
            clock: nil,
            config: config,
            animated: true
        )
        let shiftedFirst = SpringAnimation(
            from: 1,
            to: 0,
            startTime: now - 0.03,
            config: config
        )
        column.moveAnimation = MoveAnimation(animation: shiftedFirst, fromOffset: 400)
        let expectedPhysicalVel = 400.0 * shiftedFirst.velocity(at: now)
        XCTAssertLessThan(expectedPhysicalVel, 0)
        XCTAssertEqual(
            column.moveAnimation?.currentVelocity(at: now) ?? 0,
            expectedPhysicalVel,
            accuracy: 0.001
        )

        column.animateMoveFrom(
            displacement: CGPoint(x: -500, y: 0),
            clock: nil,
            config: config,
            animated: true
        )
        let second = try XCTUnwrap(column.moveAnimation)
        let restartTime = second.animation.startTime
        XCTAssertLessThan(second.fromOffset, 0)

        let physicalVelocityBefore = 400.0 * shiftedFirst.velocity(at: restartTime)
        let physicalVelocityAfter = second.currentVelocity(at: restartTime)
        XCTAssertEqual(physicalVelocityAfter, physicalVelocityBefore, accuracy: 1.0)
        XCTAssertLessThan(physicalVelocityAfter, 0)
        XCTAssertGreaterThan(second.animation.velocity(at: restartTime), 0)
    }

    func testWindowMoveAnimationPreservesPhysicalVelocityAcrossMagnitudeChange() throws {
        let now = CACurrentMediaTime()
        let config = SpringConfig.niriWindowMovement
        let window = NiriWindow(token: WindowToken(pid: 77_200, windowId: 1))
        let inFlight = SpringAnimation(from: 1, to: 0, startTime: now - 0.02, config: config)
        window.moveXAnimation = MoveAnimation(animation: inFlight, fromOffset: 200)

        window.animateMoveFrom(
            displacement: CGPoint(x: -300, y: 0),
            clock: nil,
            config: config,
            animated: true
        )
        let retargeted = try XCTUnwrap(window.moveXAnimation)
        let restartTime = retargeted.animation.startTime
        let expectedPhysicalVel = 200.0 * inFlight.velocity(at: restartTime)
        XCTAssertEqual(retargeted.currentVelocity(at: restartTime), expectedPhysicalVel, accuracy: 1.0)
    }

    func testExactOppositeDisplacementCancelsMoveAndSizeAnimationsWithoutZeroOffsetLeak() {
        let now: TimeInterval = 500
        let clock = AnimationClock(time: now)
        let frozenSpring = SpringAnimation(from: 1, to: 0, startTime: now + 10, config: .niriWindowMovement)

        let column = NiriContainer()
        column.animateMoveFrom(
            displacement: CGPoint(x: 310, y: 0),
            clock: clock,
            config: .niriWindowMovement,
            animated: true
        )
        column.moveAnimation = MoveAnimation(animation: frozenSpring, fromOffset: 310)
        XCTAssertTrue(column.hasMoveAnimationRunning)
        column.animateMoveFrom(
            displacement: CGPoint(x: -310, y: 0),
            clock: clock,
            config: .niriWindowMovement,
            animated: true
        )
        XCTAssertNil(column.moveAnimation)
        XCTAssertFalse(column.hasMoveAnimationRunning)
        XCTAssertEqual(column.renderOffset(at: now), .zero)

        let window = NiriWindow(token: WindowToken(pid: 77_201, windowId: 1))
        window.animateMoveFrom(
            displacement: CGPoint(x: 180, y: -90),
            yContainmentFrame: CGRect(x: 0, y: 0, width: 400, height: 400),
            leavingColumnIn: .horizontal,
            clock: clock,
            config: .niriWindowMovement,
            animated: true
        )
        window.moveXAnimation = MoveAnimation(animation: frozenSpring, fromOffset: 180)
        window.moveYAnimation = MoveAnimation(animation: frozenSpring, fromOffset: -90)
        window.widthAnimation = MoveAnimation(animation: frozenSpring, fromOffset: 120)
        window.heightAnimation = MoveAnimation(animation: frozenSpring, fromOffset: -60)
        XCTAssertTrue(window.hasMoveAnimationsRunning)

        window.animateMoveFrom(
            displacement: CGPoint(x: -180, y: 90),
            clock: clock,
            config: .niriWindowMovement,
            animated: true
        )
        window.animateWidthFrom(delta: -120, clock: clock, animated: true)
        window.animateHeightFrom(delta: 60, clock: clock, animated: true)

        XCTAssertNil(window.moveXAnimation)
        XCTAssertNil(window.moveYAnimation)
        XCTAssertNil(window.widthAnimation)
        XCTAssertNil(window.heightAnimation)
        XCTAssertNil(window.moveYContainmentFrame)
        XCTAssertNil(window.columnExitOrientation)
        XCTAssertFalse(window.hasMoveAnimationsRunning)

        let nonFinite = MoveAnimation(animation: frozenSpring, fromOffset: .infinity)
        XCTAssertEqual(nonFinite.currentOffset(at: now), 0)
        XCTAssertEqual(nonFinite.currentVelocity(at: now), 0)
        XCTAssertTrue(nonFinite.isComplete(at: now))
    }

    // MARK: - ViewportState.jumpOffset & Active Column Removal

    func testActiveColumnRemovalWithActivatePrevColumnOnRemovalDoesNotCorruptRebaseDelta() {
        var fixture = makeHorizontalFixture(
            spans: [400, 600, 600],
            activeIndex: 1,
            viewportWidth: 1000,
            gap: 10,
            centerMode: .never
        )
        fixture.state.viewOffset = 100
        fixture.state.activatePrevColumnOnRemoval = -500

        let previousState = fixture.state
        let context = makeContext(fixture, motion: .enabled)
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

    // MARK: - consumeWindow Double-Rebase Prevention

    func testConsumeSingleWindowColumnLeftOfActiveDoesNotDoubleRebaseViewport() {
        var fixture = makeHorizontalFixture(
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

        let context = makeContext(fixture, motion: .enabled)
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
        var fixture = makeHorizontalFixture(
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

        let context = makeContext(fixture, motion: .enabled)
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
        var fixture = makeHorizontalFixture(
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

        let context = makeContext(fixture, motion: .enabled)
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
        var fixture = makeHorizontalFixture(
            spans: [300, 300, 300],
            activeIndex: 2,
            viewportWidth: 1000,
            gap: 10,
            centerMode: .never
        )
        fixture.engine.policies = NiriStripPolicies(fitsVisibleContainerCount: true)
        fixture.state.viewOffset = -630

        let cols = fixture.engine.columns(in: fixture.workspaceId)
        let sourceWindow = cols[0].windowNodes[0]
        let targetColumn = cols[1]

        let context = makeContext(fixture, motion: .disabled)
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
