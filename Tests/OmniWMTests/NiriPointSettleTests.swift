// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriPointSettleTests: XCTestCase {
    func testMovingAColumnDuringAViewportScrollStopsTickingOnceSettled() throws {
        let fixture = makeNiriStripFixture(spans: [600, 600, 600, 600], activeIndex: 0)
        let driver = AnimationDriver()
        var before = fixture.state
        before.viewOffset = -600
        var state = before
        state.animateToOffset(0, motion: .enabled)
        driver.reconcileViewportCommit(
            workspaceId: fixture.workspaceId, previous: before, next: state, transition: state.offsetTransition, at: 100
        )
        state.clearOffsetTransition()
        before = state

        let column = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).first)
        XCTAssertTrue(fixture.engine.moveColumn(
            column, target: .last, context: makeNiriStripContext(fixture), state: &state
        ))
        XCTAssertEqual(state.offsetTransition.kind, .spring(.niriHorizontalViewMovement))
        let restart = 100.03
        driver.reconcileViewportCommit(
            workspaceId: fixture.workspaceId,
            previous: before,
            next: state,
            transition: state.offsetTransition,
            at: restart
        )

        // About 1900 pt at 6160 pt/s: 0.40 s by distance, 0.62 s with the relative velocity limit.
        XCTAssertTrue(driver.tick(in: fixture.workspaceId, at: restart + 0.38))
        XCTAssertFalse(driver.tick(in: fixture.workspaceId, at: restart + 0.42))
    }

    func testStretchingAColumnSettlesTheViewAndTheWidthByDistance() throws {
        let fixture = makeNiriStripFixture(spans: [300, 300], activeIndex: 0)
        let column = try XCTUnwrap(fixture.engine.columns(in: fixture.workspaceId).first)
        var state = fixture.state

        fixture.engine.stretchColumn(
            column,
            to: ColumnStretch(span: 400, keptSideShift: 200),
            towardTrailingEdge: true,
            context: makeNiriStripContext(fixture),
            state: &state
        )

        XCTAssertEqual(state.offsetTransition.kind, .spring(.niriHorizontalViewMovement))
        XCTAssertEqual(column.widthAnimation?.config, .niriHorizontalViewMovement)
    }

    func testAColumnMovingAgainstTheViewportStaysStillUntilBothSpringsEnd() throws {
        for speed in [1, 1.5] {
            let motion = MotionSnapshot(animationsEnabled: true, animationSpeed: speed)
            for distance in [860.0, 1700] {
                let label = "distance=\(distance) speed=\(speed)"
                let displacement = CGPoint(x: -distance, y: 0)
                let config = motion.scaled(.niriWindowMovement)
                let column = NiriContainer()
                column.animateMoveFrom(displacement: displacement, clock: nil, config: config, animated: true)
                let window = NiriWindow(token: WindowToken(pid: 77_300, windowId: 1))
                window.animateMoveFrom(displacement: displacement, clock: nil, config: config, animated: true)

                let columnTiming = try XCTUnwrap(column.moveAnimation?.animation)
                let windowMove = try XCTUnwrap(window.moveXAnimation)
                let moves: [(SpringAnimation.UnitDecay, (TimeInterval) -> CGFloat)] = [
                    (columnTiming, { column.renderOffset(at: $0).x }),
                    (.init(windowMove.animation), { windowMove.currentOffset(at: $0) })
                ]
                for (timing, offset) in moves {
                    let start = timing.startTime
                    let viewport = SpringAnimation(
                        from: 0, to: distance, startTime: start, config: motion.scaled(.niriHorizontalViewMovement)
                    )
                    XCTAssertEqual(timing.duration, viewport.duration, accuracy: 1e-9, label)
                    for tick in 0 ... 60 {
                        let time = start + Double(tick) / 120
                        let drift = distance + Double(offset(time)) - viewport.value(at: time)
                        XCTAssertEqual(drift, 0, accuracy: 0.001, "\(label) tick=\(tick)")
                    }
                }
            }
        }
    }

    func testAColumnMovingAgainstALongerOrShorterScrollNeverTurnsBack() throws {
        for (scroll, travel) in [(703.0, 711.0), (703, 1422), (1414, 711)] {
            let label = "scroll=\(scroll) travel=\(travel)"
            let column = NiriContainer()
            column.animateMoveFrom(displacement: CGPoint(x: -travel, y: 0), clock: nil, animated: true)
            let move = try XCTUnwrap(column.moveAnimation)
            let start = move.animation.startTime
            let viewport = SpringAnimation(
                from: 0, to: scroll, startTime: start, config: .niriHorizontalViewMovement
            )
            XCTAssertNotEqual(move.animation.duration, viewport.duration, accuracy: 0.0001, label)

            let direction = travel > scroll ? 1.0 : -1
            var furthest = -Double.infinity
            for step in 0 ... 5000 {
                let time = start + Double(step) / 10000
                let position = direction * (Double(column.renderOffset(at: time).x) - viewport.value(at: time))
                XCTAssertGreaterThanOrEqual(position, furthest - 0.001, "\(label) step=\(step)")
                furthest = max(furthest, position)
            }
        }
    }

    func testShiftingAColumnMoveSettlesByItsNewDistance() throws {
        let column = NiriContainer()
        column.animateMoveFrom(displacement: CGPoint(x: 310, y: 0), clock: nil, animated: true)
        let original = try XCTUnwrap(column.moveAnimation?.animation)

        column.shift(
            by: -300,
            orientation: .horizontal,
            timing: .init(startTime: original.startTime, config: SpringConfig.niriWindowMovement.settlingInPoints())
        )

        let shifted = try XCTUnwrap(column.moveAnimation)
        let viewport = SpringAnimation(from: 0, to: 10, startTime: 0, config: .niriHorizontalViewMovement)
        XCTAssertEqual(shifted.fromOffset, 10)
        XCTAssertEqual(shifted.animation.startTime, original.startTime)
        XCTAssertEqual(shifted.animation.duration, viewport.duration, accuracy: 1e-9)
        XCTAssertLessThan(shifted.animation.duration, original.duration)
    }
}
