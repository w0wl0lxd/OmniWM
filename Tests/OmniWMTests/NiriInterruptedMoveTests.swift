// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class NiriInterruptedMoveTests: XCTestCase {
    func testInterruptedMoveAnimationNearCompletionRestartsFreshSpringInsteadOfSnapping() throws {
        let fixture = makeNiriStripFixture(spans: [300, 300, 300, 300], activeIndex: 0, gap: 10)
        let now = CACurrentMediaTime()
        let config = SpringConfig.niriWindowMovement
        let probeSpring = SpringAnimation.UnitDecay(startTime: 0, config: config)
        let nearCompletionStart = now - probeSpring.duration + 0.001

        let trailingColumn = fixture.engine.columns(in: fixture.workspaceId)[3]
        let expiringSpring = SpringAnimation.UnitDecay(startTime: nearCompletionStart, config: config)
        trailingColumn.shift(by: 310, orientation: .horizontal, timing: expiringSpring)
        let valueBeforeInterrupt = expiringSpring.value(at: now)
        XCTAssertGreaterThan(valueBeforeInterrupt, 0.0005)

        let context = makeNiriStripContext(fixture, motion: .enabled)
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
            310 + 310 * expiringSpring.value(at: start),
            accuracy: 1.0
        )
        let afterOldExpiry = max(start, nearCompletionStart + probeSpring.duration) + 0.016
        XCTAssertFalse(restarted.animation.isComplete(at: afterOldExpiry))
        XCTAssertGreaterThan(abs(trailingColumn.renderOffset(at: afterOldExpiry).x), 100)
    }

    func testInterruptedMoveAnimationAfterExpiryStillAnimatesNewShift() throws {
        let fixture = makeNiriStripFixture(spans: [300, 300, 300], activeIndex: 0, gap: 10)
        let now = CACurrentMediaTime()
        let config = SpringConfig.niriWindowMovement
        let expiredSpring = SpringAnimation.UnitDecay(startTime: now - 10, config: config)
        XCTAssertTrue(expiredSpring.isComplete(at: now))

        let trailingColumn = fixture.engine.columns(in: fixture.workspaceId)[2]
        trailingColumn.shift(by: 310, orientation: .horizontal, timing: expiredSpring)

        let context = makeNiriStripContext(fixture, motion: .enabled)
        fixture.engine.animateColumnsForAddition(
            columnIndex: 1,
            context: context,
            state: fixture.state
        )

        let restarted = try XCTUnwrap(trailingColumn.moveAnimation)
        let start = restarted.animation.startTime
        XCTAssertFalse(restarted.animation.isComplete(at: start + 0.016))
        XCTAssertEqual(restarted.fromOffset, -310, accuracy: 0.5)
        XCTAssertEqual(trailingColumn.renderOffset(at: start).x, -310, accuracy: 0.5)
    }

    func testMoveAnimationVelocityPreservesPhysicalVelocityAcrossSignReversal() throws {
        let now = CACurrentMediaTime()
        let config = SpringConfig.niriWindowMovement
        let column = NiriContainer()
        let shiftedFirst = SpringAnimation.UnitDecay(startTime: now - 0.03, config: config)
        column.shift(by: 400, orientation: .horizontal, timing: shiftedFirst)
        let expectedPhysicalVel = 400.0 * shiftedFirst.velocity(at: now)
        XCTAssertLessThan(expectedPhysicalVel, 0)
        XCTAssertEqual(
            Double(column.moveAnimation?.speed(at: now) ?? 0),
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
        let physicalVelocityAfter = Double(second.speed(at: restartTime))
        XCTAssertEqual(physicalVelocityAfter, physicalVelocityBefore, accuracy: 1.0)
        XCTAssertLessThan(physicalVelocityAfter, 0)
        XCTAssertGreaterThan(second.animation.velocity(at: restartTime), 0)
    }

    func testShiftingARetargetedSpringNearItsStartKeepsPhysicalVelocity() throws {
        let fixture = makeNiriStripFixture(spans: [300, 300, 300], activeIndex: 0, gap: 10)
        let context = makeNiriStripContext(fixture, motion: .enabled)
        let columns = fixture.engine.columns(in: fixture.workspaceId)
        let trailingColumn = columns[2]
        try startFrozenMove(on: trailingColumn, fromOffset: 310, unitVelocity: -9)

        fixture.engine.animateColumnsAroundRemoval(
            columns: columns,
            removedIdx: 1,
            activeIdx: 0,
            offset: -350,
            context: context
        )
        let reversed = try XCTUnwrap(trailingColumn.moveAnimation)
        let reversedUnitVelocity = reversed.animation.velocity(at: reversed.animation.startTime)
        XCTAssertEqual(reversed.fromOffset, -40, accuracy: 0.5)
        XCTAssertGreaterThan(reversedUnitVelocity, 0)

        let frozenReversed = try startFrozenMove(
            on: trailingColumn, fromOffset: reversed.fromOffset, unitVelocity: reversedUnitVelocity
        )
        fixture.engine.animateColumnsAroundRemoval(
            columns: columns,
            removedIdx: 1,
            activeIdx: 0,
            offset: 310,
            context: context
        )

        let restarted = try XCTUnwrap(trailingColumn.moveAnimation)
        let restartTime = restarted.animation.startTime
        XCTAssertEqual(restarted.fromOffset, 270, accuracy: 0.5)
        XCTAssertEqual(restarted.speed(at: restartTime), -2790, accuracy: 1.0)
        XCTAssertEqual(
            restarted.speed(at: restartTime),
            frozenReversed.speed(at: restartTime),
            accuracy: 1.0
        )
    }

    func testShiftingAFreshSpringByItsExactOppositeCancelsIt() throws {
        let column = NiriContainer()
        column.animateMoveFrom(
            displacement: CGPoint(x: 310, y: 0),
            clock: nil,
            config: .niriWindowMovement,
            animated: true
        )
        let start = try XCTUnwrap(column.moveAnimation?.animation.startTime)

        column.shift(by: -310, orientation: .horizontal, timing: .init(startTime: start, config: .niriWindowMovement))
        XCTAssertNil(column.moveAnimation)
        XCTAssertFalse(column.hasMoveAnimationRunning)
        XCTAssertEqual(column.renderOffset(at: start), .zero)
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
        let now = CACurrentMediaTime()
        let frozenSpring = SpringAnimation(from: 1, to: 0, startTime: now + 3600, config: .niriWindowMovement)

        let column = NiriContainer()
        column.shift(by: 310, orientation: .horizontal, timing: .init(frozenSpring))
        XCTAssertTrue(column.hasMoveAnimationRunning)
        column.animateMoveFrom(
            displacement: CGPoint(x: -310, y: 0),
            clock: nil,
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
            clock: nil,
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
            clock: nil,
            config: .niriWindowMovement,
            animated: true
        )
        window.animateWidthFrom(delta: -120, clock: nil, animated: true)
        window.animateHeightFrom(delta: 60, clock: nil, animated: true)

        XCTAssertNil(window.moveXAnimation)
        XCTAssertNil(window.moveYAnimation)
        XCTAssertNil(window.widthAnimation)
        XCTAssertNil(window.heightAnimation)
        XCTAssertNil(window.moveYContainmentFrame)
        XCTAssertNil(window.columnExitOrientation)
        XCTAssertFalse(window.hasMoveAnimationsRunning)
    }

    @discardableResult
    private func startFrozenMove(
        on column: NiriContainer, fromOffset: CGFloat, unitVelocity: Double
    ) throws -> NiriContainer.ColumnMove {
        column.stopAnimations()
        column.shift(by: fromOffset, orientation: .horizontal, timing: .init(
            startTime: CACurrentMediaTime() + 3600, config: .niriWindowMovement, initialVelocity: unitVelocity
        ))
        return try XCTUnwrap(column.moveAnimation)
    }

    func testNonFiniteMoveOffsetIsCompleteAndStationary() {
        let now = CACurrentMediaTime()
        let frozenSpring = SpringAnimation(from: 1, to: 0, startTime: now + 3600, config: .niriWindowMovement)
        let nonFinite = MoveAnimation(animation: frozenSpring, fromOffset: .infinity)
        XCTAssertEqual(nonFinite.currentOffset(at: now), 0)
        XCTAssertEqual(nonFinite.currentVelocity(at: now), 0)
        XCTAssertTrue(nonFinite.isComplete(at: now))
    }
}
