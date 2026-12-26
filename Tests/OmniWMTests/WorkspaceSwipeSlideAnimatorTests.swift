// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import QuartzCore
import XCTest

final class WorkspaceSwipeSlideAnimatorTests: XCTestCase {
    private static let scale: CGFloat = 2
    private static let travel = CGVector(dx: 0, dy: 1126)
    private static let travelPixels = 1126.0 * 2
    private static let quarterPixel = 0.125
    private static let start = 288_343.0
    private static let ownerSpeed = MotionSnapshot(animationsEnabled: true, animationSpeed: 1.5)

    func testSlideFromRestFollowsTheAnalyticSpring() throws {
        let motion = restingMotion(startTime: Self.start)
        let slide = animator(motion)

        try assertLayersFollow(slide) { CGFloat(motion.progress(at: $0)) * Self.travel.dy }
    }

    func testFlickFollowsTheAnalyticSpring() throws {
        let motion = flickedMotion()
        XCTAssertEqual(motion.target, 1)
        XCTAssertGreaterThan(motion.velocity(at: Self.start), 4)
        let slide = animator(motion)

        let animation = try XCTUnwrap(slide.makeAnimations().first)
        XCTAssertEqual(animation.initialVelocity, motion.velocity(at: Self.start) / 0.8, accuracy: 1e-6)
        try assertLayersFollow(slide) { CGFloat(motion.progress(at: $0)) * Self.travel.dy }
    }

    func testCancelledSwipeReturnsToItsSource() throws {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 90, timestamp: 1.1)
        XCTAssertTrue(motion.release(
            timestamp: 1.4, allowFlick: true, animationTime: Self.start,
            motion: Self.ownerSpeed, travelPixels: Self.travelPixels
        ))
        XCTAssertEqual(motion.target, 0)
        let slide = animator(motion)

        XCTAssertEqual(slide.remaining(at: Self.start).dy, 0.3 * 1126, accuracy: 1e-6)
        try assertLayersFollow(slide, finalSourceOffset: 0) { CGFloat(motion.progress(at: $0)) * Self.travel.dy }
    }

    func testChainedSlideFollowsBothAnalyticSprings() throws {
        let first = restingMotion(startTime: Self.start)
        let second = restingMotion(startTime: Self.start + 0.06)
        let slide = animator(second, carrying: animator(first))

        try assertLayersFollow(slide) { time in
            CGFloat(second.progress(at: time) + first.progress(at: time) - 1) * Self.travel.dy
        }
    }

    func testChainedSlideKeepsPositionAndVelocityAtTheHandOff() {
        let handOff = Self.start + 0.06
        for first in [restingMotion(startTime: Self.start), flickedMotion()] {
            let predecessor = animator(first)
            let chained = animator(restingMotion(startTime: handOff), carrying: predecessor)

            // The predecessor's destination rests at 0. It is the source of the chained slide, which rests at `travel`.
            let before = presented(predecessor.makeAnimations(), at: handOff)
            let after = presented(chained.makeAnimations(), at: handOff)
            XCTAssertLessThan(before.offset.dy, -50)
            XCTAssertGreaterThan(before.velocity.dy, 1000)
            XCTAssertEqual(Self.travel.dy + after.offset.dy, before.offset.dy, accuracy: 1e-6)
            XCTAssertEqual(after.velocity.dy, before.velocity.dy, accuracy: 1e-6)

            XCTAssertEqual(
                Self.travel.dy + chained.remaining(at: handOff).dy, predecessor.remaining(at: handOff).dy,
                accuracy: 1e-6
            )
            XCTAssertEqual(chained.velocity(at: handOff).dy, predecessor.velocity(at: handOff).dy, accuracy: 1e-6)
        }
    }

    func testChainedSlideKeepsTheOriginalBeginTimesAndDropsFinishedSprings() throws {
        let first = animator(restingMotion(startTime: Self.start))
        let second = animator(restingMotion(startTime: Self.start + 0.1), carrying: first)
        let third = animator(restingMotion(startTime: Self.start + 0.2), carrying: second)
        let firstEnd = try XCTUnwrap(first.endTime)
        XCTAssertGreaterThan(firstEnd, Self.start + 0.2)

        XCTAssertEqual(
            third.makeAnimations().map(\.beginTime), [Self.start, Self.start + 0.1, Self.start + 0.2]
        )
        let original = try XCTUnwrap(first.makeAnimations().first)
        let carried = try XCTUnwrap(third.makeAnimations().first)
        XCTAssertEqual(carried.duration, original.duration)
        XCTAssertEqual(carried.fromValue as? NSValue, original.fromValue as? NSValue)

        let late = animator(restingMotion(startTime: firstEnd + 0.01), carrying: third)
        XCTAssertEqual(
            late.makeAnimations().map(\.beginTime), [Self.start + 0.1, Self.start + 0.2, firstEnd + 0.01]
        )
        let end = try XCTUnwrap(late.endTime)
        XCTAssertFalse(late.isComplete(at: end - 0.001))
        XCTAssertTrue(late.isComplete(at: end + 0.001))
    }

    func testAtMostAQuarterPixelIsLeftWhenTheAnimationEnds() throws {
        for speed in [0.25, 1, 1.5, 4] {
            let snapshot = MotionSnapshot(animationsEnabled: true, animationSpeed: speed)
            for motion in [restingMotion(startTime: Self.start, motion: snapshot), flickedMotion(motion: snapshot)] {
                let animation = try XCTUnwrap(animator(motion).makeAnimations().first)
                let end = closedForm(animation, elapsed: animation.duration)
                XCTAssertLessThanOrEqual(abs(end.offset.dy), Self.quarterPixel)
                XCTAssertTrue(motion.isComplete(at: Self.start + animation.duration + 0.001))
            }
        }
    }

    func testAnimationIsAnAdditiveCriticalSpringWithAnExplicitStart() throws {
        let slide = animator(restingMotion(startTime: Self.start))
        XCTAssertEqual(slide.makeAnimations().count, 1)
        let animation = try XCTUnwrap(slide.makeAnimations().first)

        XCTAssertEqual(animation.keyPath, "position")
        XCTAssertTrue(animation.isAdditive)
        XCTAssertEqual(animation.mass, 1)
        XCTAssertEqual(animation.stiffness, 2250)
        XCTAssertEqual(animation.damping, 2 * 2250.0.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(animation.initialVelocity, 0)
        XCTAssertEqual((animation.fromValue as? NSValue)?.pointValue, CGPoint(x: 0, y: -1126))
        XCTAssertEqual((animation.toValue as? NSValue)?.pointValue, .zero)
        XCTAssertEqual(animation.beginTime, Self.start)
        XCTAssertEqual(animation.fillMode, .backwards)
        XCTAssertTrue(animation.isRemovedOnCompletion)
        XCTAssertEqual(animation.preferredFrameRateRange.preferred, 120)
        XCTAssertEqual(slide.remaining(at: Self.start - 1).dy, -1126)
    }

    func testTravelIsAlignedToDevicePixels() {
        let motion = restingMotion(startTime: Self.start)
        for (scale, expected) in [(CGFloat(2), CGFloat(-1161.5)), (1, -1162)] {
            let slide = WorkspaceSwipeSlideAnimator(motion: motion, travel: CGVector(dx: -1161.68, dy: 0), scale: scale)
            XCTAssertEqual(slide.travel, CGVector(dx: expected, dy: 0))
            XCTAssertEqual(slide.remaining(at: Self.start), CGVector(dx: -expected, dy: 0))
        }
    }

    func testZeroTravelHasNoAnimation() {
        let motion = restingMotion(startTime: Self.start)
        for travel in [CGVector.zero, CGVector(dx: 0, dy: 0.1), CGVector(dx: CGFloat.nan, dy: 1126)] {
            assertNothingMoves(WorkspaceSwipeSlideAnimator(motion: motion, travel: travel, scale: Self.scale))
        }
        let unmoved = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        assertNothingMoves(animator(unmoved))
        XCTAssertTrue(unmoved.release(
            timestamp: 1.1, allowFlick: true, animationTime: Self.start, travelPixels: Self.travelPixels
        ))
        assertNothingMoves(animator(unmoved))
    }

    func testCarriedSpringSurvivesASlideWithoutTravel() {
        let predecessor = animator(restingMotion(startTime: Self.start))
        let unmoved = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        let slide = animator(unmoved, carrying: predecessor)

        XCTAssertEqual(slide.makeAnimations().map(\.beginTime), [Self.start])
        XCTAssertEqual(slide.remaining(at: Self.start + 0.05), predecessor.remaining(at: Self.start + 0.05))
    }

    func testInstallGivesEveryLayerTheSameSpringsAndReplacesOldOnes() throws {
        let layers = [CALayer(), CALayer(), CALayer()]
        layers[0].add(CABasicAnimation(keyPath: "opacity"), forKey: "fade")
        let first = animator(restingMotion(startTime: Self.start))
        let chained = animator(restingMotion(startTime: Self.start + 0.06), carrying: first)

        chained.install(on: layers)
        for layer in layers {
            let springs = try slideAnimations(of: layer)
            XCTAssertEqual(springs.map(\.beginTime), [Self.start, Self.start + 0.06])
            XCTAssertEqual(springs.map(\.stiffness), [2250, 2250])
            for spring in springs {
                XCTAssertEqual((spring.fromValue as? NSValue)?.pointValue, CGPoint(x: 0, y: -1126))
            }
        }

        first.install(on: layers)
        for layer in layers {
            XCTAssertEqual(try slideAnimations(of: layer).map(\.beginTime), [Self.start])
        }

        layers.forEach(WorkspaceSwipeSlideAnimator.remove(from:))
        for layer in layers {
            XCTAssertTrue(try slideAnimations(of: layer).isEmpty)
        }
        XCTAssertNotNil(layers[0].animation(forKey: "fade"))
    }

    private func animator(
        _ motion: WorkspaceSwipeMotion, carrying predecessor: WorkspaceSwipeSlideAnimator? = nil
    ) -> WorkspaceSwipeSlideAnimator {
        WorkspaceSwipeSlideAnimator(motion: motion, travel: Self.travel, scale: Self.scale, carrying: predecessor)
    }

    private func restingMotion(
        startTime: TimeInterval, motion snapshot: MotionSnapshot = WorkspaceSwipeSlideAnimatorTests.ownerSpeed
    ) -> WorkspaceSwipeMotion {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        XCTAssertTrue(motion.animateToDestination(
            startTime: startTime, motion: snapshot, travelPixels: Self.travelPixels
        ))
        return motion
    }

    private func flickedMotion(
        motion snapshot: MotionSnapshot = WorkspaceSwipeSlideAnimatorTests
            .ownerSpeed
    ) -> WorkspaceSwipeMotion {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 60, timestamp: 1.04)
        XCTAssertTrue(motion.release(
            timestamp: 1.05, allowFlick: true, animationTime: Self.start,
            motion: snapshot, travelPixels: Self.travelPixels
        ))
        return motion
    }

    private func slideAnimations(of layer: CALayer) throws -> [CASpringAnimation] {
        try (layer.animationKeys() ?? []).filter { $0 != "fade" }.sorted().map {
            try XCTUnwrap(layer.animation(forKey: $0) as? CASpringAnimation)
        }
    }

    private func assertNothingMoves(_ slide: WorkspaceSwipeSlideAnimator, line: UInt = #line) {
        XCTAssertTrue(slide.isEmpty, line: line)
        XCTAssertTrue(slide.makeAnimations().isEmpty, line: line)
        XCTAssertNil(slide.endTime, line: line)
        XCTAssertTrue(slide.isComplete(at: Self.start), line: line)
        XCTAssertEqual(slide.remaining(at: Self.start), .zero, line: line)
        XCTAssertEqual(slide.velocity(at: Self.start), .zero, line: line)
    }

    private func assertLayersFollow(
        _ slide: WorkspaceSwipeSlideAnimator, finalSourceOffset: CGFloat = 1126,
        line: UInt = #line, expectedSourceOffset: (TimeInterval) -> CGFloat
    ) throws {
        let animations = slide.makeAnimations()
        let begin = try XCTUnwrap(animations.map(\.beginTime).max())
        let end = try XCTUnwrap(slide.endTime)
        XCTAssertGreaterThan(end, begin + 0.1, line: line)
        for sample in 0 ..< 100 {
            let time = begin + (end - begin) * Double(sample) / 98
            let sourceOffset = finalSourceOffset + presented(animations, at: time).offset.dy
            XCTAssertEqual(sourceOffset, expectedSourceOffset(time), accuracy: 0.25, "sample \(sample)", line: line)
            XCTAssertEqual(
                finalSourceOffset + slide.remaining(at: time).dy, expectedSourceOffset(time), accuracy: 1e-6,
                "sample \(sample)", line: line
            )
        }
    }

    private func presented(
        _ animations: [CASpringAnimation], at time: TimeInterval
    ) -> (offset: CGVector, velocity: CGVector) {
        var total = (offset: CGVector.zero, velocity: CGVector.zero)
        for animation in animations where time - animation.beginTime < animation.duration {
            let part = closedForm(animation, elapsed: max(0, time - animation.beginTime))
            total.offset.dx += part.offset.dx
            total.offset.dy += part.offset.dy
            total.velocity.dx += part.velocity.dx
            total.velocity.dy += part.velocity.dy
        }
        return total
    }

    // Core Animation's critically damped spring. Its velocity is in travels per second, positive toward the end value.
    private func closedForm(
        _ animation: CASpringAnimation, elapsed: TimeInterval
    ) -> (offset: CGVector, velocity: CGVector) {
        let initialVelocity = Double(animation.initialVelocity)
        let frequency = Double(animation.stiffness / animation.mass).squareRoot()
        XCTAssertEqual(Double(animation.damping), 2 * Double(animation.mass) * frequency, accuracy: 1e-9)
        let slope = frequency - initialVelocity
        let envelope = exp(-frequency * elapsed)
        let left = envelope * (1 + slope * elapsed)
        let rate = -envelope * (initialVelocity + frequency * slope * elapsed)
        let from = (animation.fromValue as? NSValue)?.pointValue ?? .zero
        return (
            CGVector(dx: from.x * left, dy: from.y * left),
            CGVector(dx: from.x * rate, dy: from.y * rate)
        )
    }
}
