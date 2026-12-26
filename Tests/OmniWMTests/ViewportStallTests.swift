// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class ViewportStallTests: XCTestCase {
    private final class MediaClock {
        var time: TimeInterval = 100
    }

    private static let frame = 1.0 / 120
    private let workspaceId = WorkspaceDescriptor.ID()
    private let clock = MediaClock()

    private func makeDriver() -> AnimationDriver {
        let driver = AnimationDriver()
        let clock = clock
        driver.mediaTime = { clock.time }
        return driver
    }

    private func commit(
        _ driver: AnimationDriver,
        in workspaceId: WorkspaceDescriptor.ID? = nil,
        from previousOffset: CGFloat = 0,
        mutate: (inout ViewportState) -> Void
    ) {
        var previous = ViewportState()
        previous.viewOffset = previousOffset
        var next = previous
        mutate(&next)
        driver.reconcileViewportCommit(
            workspaceId: workspaceId ?? self.workspaceId,
            previous: previous,
            next: next,
            transition: next.offsetTransition
        )
    }

    private func tick(_ driver: AnimationDriver, at time: TimeInterval) -> TimeInterval {
        driver.advanceSampleTime(in: workspaceId, to: time, frameInterval: Self.frame)
    }

    private func scroll(to target: Double = 800, startTime: TimeInterval = 0) -> SpringAnimation {
        SpringAnimation(from: 0, to: target, startTime: startTime, config: .niriHorizontalViewMovement)
    }

    func testAStalledStartMovesTheStripByTwoFramesAtMost() throws {
        let driver = makeDriver()
        let spring = scroll()
        commit(driver) { $0.springOffset(to: 800) }

        let first = tick(driver, at: 100.1)

        XCTAssertEqual(first, 100 + 2 * Self.frame, accuracy: 1e-9)
        let offset = try XCTUnwrap(driver.liveViewOffset(in: workspaceId, semanticOffset: 800, at: first))
        XCTAssertEqual(Double(offset), spring.value(at: 2 * Self.frame), accuracy: 1e-6)
        XCTAssertLessThan(offset, 80)
        XCTAssertGreaterThan(spring.value(at: 0.1), 600)
    }

    func testAStalledStartDelaysTheScrollWithoutStretchingIt() {
        let driver = makeDriver()
        let duration = scroll().duration
        commit(driver) { $0.springOffset(to: 800) }

        var ticks = 0
        var last = -TimeInterval.infinity
        while ticks < 200 {
            let time = tick(driver, at: 100.1 + Double(ticks) * Self.frame)
            XCTAssertGreaterThan(time, last)
            last = time
            ticks += 1
            if !driver.tick(in: workspaceId, at: time) { break }
        }

        // The first tick draws frame two and each later tick draws one more.
        XCTAssertEqual(ticks, Int((duration / Self.frame).rounded(.up)) - 1)
        XCTAssertFalse(driver.hasMotion(in: workspaceId))
    }

    func testAnOnTimeStartKeepsRealTime() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }

        XCTAssertEqual(tick(driver, at: 100.015), 100.015)
        XCTAssertEqual(tick(driver, at: 100.023), 100.023)
    }

    func testStallsAfterTheFirstTickShareOneBoundedDelay() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }

        let first = tick(driver, at: 100.01)
        let second = tick(driver, at: 100.11)
        XCTAssertEqual(second - first, 2 * Self.frame, accuracy: 1e-9)
        XCTAssertEqual(tick(driver, at: 100.21), 100.11, accuracy: 1e-9)
        XCTAssertEqual(tick(driver, at: 100.31), 100.21, accuracy: 1e-9)
    }

    func testConsecutiveStallsDoNotMoveTheOpeningJumpToTheSecondFrame() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }

        let first = tick(driver, at: 100.1)
        XCTAssertEqual(tick(driver, at: 100.2) - first, 2 * Self.frame, accuracy: 1e-9)
        XCTAssertEqual(tick(driver, at: 100.3), first + 0.1, accuracy: 1e-9)
    }

    func testALateTickSamplesTheCurrentTime() {
        XCTAssertEqual(LayoutRefreshController.tickSampleTime(target: 100.008, now: 100), 100.008)
        XCTAssertEqual(LayoutRefreshController.tickSampleTime(target: 99.94, now: 100), 100)

        // The late tick draws the same two frames as an on-time tick would after the same stall.
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }
        let time = LayoutRefreshController.tickSampleTime(target: 100.04, now: 100.1)
        XCTAssertEqual(tick(driver, at: time), 100 + 2 * Self.frame, accuracy: 1e-9)
        XCTAssertEqual(tick(driver, at: 100.1 + Self.frame), 100 + 3 * Self.frame, accuracy: 1e-9)
    }

    func testARelayoutBeforeTheFirstTickDrawsTheStart() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }

        clock.time = 100.08
        XCTAssertEqual(driver.sampleTime(in: workspaceId), 100)
        XCTAssertEqual(driver.liveViewOffset(in: workspaceId, semanticOffset: 800), 0)
        let first = tick(driver, at: 100.1)
        clock.time = 100.1 + Self.frame / 2
        let between = driver.sampleTime(in: workspaceId)
        let second = tick(driver, at: 100.1 + Self.frame)

        XCTAssertEqual(between - first, Self.frame / 2, accuracy: 1e-9)
        XCTAssertEqual(second - first, Self.frame, accuracy: 1e-9)
    }

    func testARetargetAfterAStallContinuesFromTheDrawnPosition() throws {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }
        let first = tick(driver, at: 100.1)
        let drawn = try XCTUnwrap(driver.liveViewOffset(in: workspaceId, semanticOffset: 800, at: first))

        clock.time = 100.1
        commit(driver, from: 800) { $0.springOffset(to: 1600) }
        let resumed = try XCTUnwrap(driver.liveViewOffset(in: workspaceId, semanticOffset: 1600))
        XCTAssertEqual(resumed, drawn, accuracy: 1e-6)
        let second = tick(driver, at: 100.2)

        XCTAssertEqual(second - first, 2 * Self.frame, accuracy: 1e-9)
        let moved = try XCTUnwrap(driver.liveViewOffset(in: workspaceId, semanticOffset: 1600, at: second))
        XCTAssertGreaterThan(moved, drawn)
        XCTAssertLessThan(moved, 400)
    }

    func testHeldFocusKeysUnderLoadKeepUpWithRealTime() throws {
        // Focus repeats every 30 ms and the display ticks every 100 ms.
        let driver = makeDriver()
        let realTimeDriver = makeDriver()
        let start = clock.time
        var target: CGFloat = 0
        var lags: [TimeInterval] = []
        var offsets: (paced: CGFloat, realTime: CGFloat) = (0, 0)
        for step in 0 ... 100 {
            clock.time = start + Double(step) / 100
            if step % 3 == 0 {
                for driver in [driver, realTimeDriver] {
                    commit(driver, from: target) { $0.springOffset(to: target + 800) }
                }
                target += 800
            }
            guard step > 0, step % 10 == 0 else { continue }
            let paced = tick(driver, at: clock.time)
            let realTime = realTimeDriver.advanceSampleTime(in: workspaceId, to: clock.time)
            lags.append(clock.time - paced)
            offsets = try (
                XCTUnwrap(driver.liveViewOffset(in: workspaceId, semanticOffset: target, at: paced)),
                XCTUnwrap(realTimeDriver.liveViewOffset(in: workspaceId, semanticOffset: target, at: realTime))
            )
        }

        let openingStall = 0.1 - 2 * Self.frame
        XCTAssertEqual(lags.count, 10)
        XCTAssertEqual(try XCTUnwrap(lags.first), openingStall, accuracy: 1e-9)
        XCTAssertEqual(lags, lags.sorted())
        for lag in lags.dropFirst(2) {
            XCTAssertEqual(lag, openingStall + 0.1, accuracy: 1e-9)
        }
        XCTAssertEqual(offsets.paced, offsets.realTime, accuracy: 20)
    }

    func testAScrollOverRunningColumnSpringsSharesTheRetargetBudget() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }
        let finished = tick(driver, at: 102)
        let settled = tick(driver, at: 104)
        XCTAssertEqual(settled - finished, 2, accuracy: 1e-9)
        XCTAssertFalse(driver.tick(in: workspaceId, at: settled))

        // The strip has settled, but the layout still samples this clock for its column springs.
        clock.time = 104
        commit(driver, from: 800) { $0.springOffset(to: 1600) }
        XCTAssertEqual(tick(driver, at: 104.3) - settled, 0.2, accuracy: 1e-9)

        driver.endSampling(in: workspaceId)
        clock.time = 105
        commit(driver, from: 1600) { $0.springOffset(to: 800) }
        XCTAssertEqual(tick(driver, at: 105.3), 105 + 2 * Self.frame, accuracy: 1e-9)
    }

    func testAScrollWithoutTicksFollowsRealTimeAfterOneSecond() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }

        clock.time = 100.9
        XCTAssertEqual(driver.liveViewOffset(in: workspaceId, semanticOffset: 800), 0)
        clock.time = 101.1
        XCTAssertEqual(driver.liveViewOffset(in: workspaceId, semanticOffset: 800), 800)
        XCTAssertEqual(tick(driver, at: 101.2), 101.2)
    }

    func testTheFirstTickAfterASleepDoesNotReplayTheScroll() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }

        let first = tick(driver, at: 160)

        XCTAssertEqual(first, 160)
        XCTAssertFalse(driver.tick(in: workspaceId, at: first))
    }

    func testAGestureFollowsTheFingersWhileColumnSpringsKeepTheirPace() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }
        let first = tick(driver, at: 100.1)
        XCTAssertEqual(first, 100 + 2 * Self.frame, accuracy: 1e-9)
        driver.gestureLivenessNow = { 100.11 }

        driver.beginGesture(in: workspaceId, isTrackpad: true, timestamp: 100.11)
        driver.updateGesture(
            in: workspaceId, delta: 60, timestamp: 100.11,
            isTrackpad: true, viewportWidth: AnimationDriver.gestureWorkingAreaMovement
        )

        // A column spring that the scroll left running advances by one frame, not by the whole delay.
        let second = tick(driver, at: 100.1 + Self.frame)
        XCTAssertEqual(second - first, Self.frame, accuracy: 1e-9)
        XCTAssertEqual(driver.tickResult(in: workspaceId, at: second), .running)
        XCTAssertEqual(driver.liveViewOffset(in: workspaceId, semanticOffset: 100, at: second), 160)
    }

    func testAGestureBeforeTheFirstTickStillAbsorbsTheStall() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }
        driver.gestureLivenessNow = { 100.05 }

        driver.beginGesture(in: workspaceId, isTrackpad: true, timestamp: 100.05)

        XCTAssertEqual(tick(driver, at: 100.1), 100 + 2 * Self.frame, accuracy: 1e-9)
    }

    func testAReleasedSwipeAbsorbsItsWholeStall() {
        let driver = makeDriver()
        driver.gestureLivenessNow = { 100 }
        driver.beginGesture(in: workspaceId, isTrackpad: true, timestamp: 100)
        XCTAssertEqual(tick(driver, at: 100), 100)

        commit(driver) { $0.springOffset(to: 800) }

        XCTAssertEqual(tick(driver, at: 100.3), 100 + 2 * Self.frame, accuracy: 1e-9)
    }

    func testMomentumAndEdgeScrollStartInRealTime() {
        for startsEdgeScroll in [false, true] {
            clock.time = 100
            let driver = makeDriver()
            commit(driver) { state in
                if startsEdgeScroll {
                    state.edgeScrollOffset(to: 800, speed: 1000)
                } else {
                    state.decelerateOffset(to: 800)
                }
            }

            clock.time = 100.05
            XCTAssertEqual(driver.sampleTime(in: workspaceId), 100.05)
            XCTAssertEqual(tick(driver, at: 100.1), 100.1)
        }
    }

    func testRemovingMotionsDropsTheDelay() {
        let driver = makeDriver()
        commit(driver) { $0.springOffset(to: 800) }
        XCTAssertLessThan(tick(driver, at: 100.1), 100.05)

        driver.removeMotions(for: [workspaceId])

        XCTAssertEqual(tick(driver, at: 100.2), 100.2)
    }

    func testColumnSpringsStartedDuringAStallStayInStepWithTheStrip() throws {
        let fixture = makeNiriStripFixture(spans: [400, 400, 400], activeIndex: 0)
        let driver = makeDriver()
        let workspaceId = fixture.workspaceId
        clock.time = CACurrentMediaTime() - 0.1
        fixture.engine.sampleClock = { workspaceId in
            MainActor.assumeIsolated { driver.sampleTime(in: workspaceId) }
        }
        commit(driver, in: workspaceId) { $0.springOffset(to: 410) }
        let start = clock.time
        clock.time = start + 0.1

        let column = fixture.engine.columns(in: workspaceId)[2]
        let animate = {
            column.animateMoveFrom(
                displacement: CGPoint(x: 410, y: 0),
                clock: nil,
                config: .niriHorizontalViewMovement,
                animated: true
            )
        }
        animate()
        XCTAssertEqual(try XCTUnwrap(column.moveAnimation).animation.startTime, start, accuracy: 0.002)
        column.stopAnimations()
        XCTAssertEqual(fixture.engine.beginLayoutPass(in: workspaceId), start)
        animate()
        fixture.engine.endLayoutPass(in: workspaceId)
        XCTAssertEqual(try XCTUnwrap(column.moveAnimation).animation.startTime, start, accuracy: 0.002)

        let time = driver.advanceSampleTime(in: workspaceId, to: start + 0.1, frameInterval: Self.frame)
        let strip = try XCTUnwrap(driver.liveViewOffset(in: workspaceId, semanticOffset: 410, at: time))
        XCTAssertGreaterThan(strip, 10)
        XCTAssertEqual(column.renderOffset(at: time).x, 410 - strip, accuracy: 10)
    }
}
