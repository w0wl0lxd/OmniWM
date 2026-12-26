// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

final class SpringAnimationTests: XCTestCase {
    func testInterruptedColumnMovePreservesSpeedInBothDirections() throws {
        let config = SpringConfig.niriWindowMovement
        let frequency = sqrt(config.stiffness)
        let columnWidth: CGFloat = 100
        for displacement in [columnWidth, -2 * columnWidth] {
            let column = NiriContainer()
            let clock = AnimationClock()
            let prior = SpringAnimation.UnitDecay(startTime: clock.now(), config: config, initialVelocity: -frequency)
            column.shift(by: columnWidth, orientation: .horizontal, timing: prior)
            column.animateMoveFrom(
                displacement: CGPoint(x: displacement, y: 0), clock: clock, config: config, animated: true
            )

            let move = try XCTUnwrap(column.moveAnimation)
            let interruption = move.animation.startTime
            let rate = prior.velocity(at: interruption)
            XCTAssertLessThan(rate, 0)
            XCTAssertEqual(move.fromOffset, displacement + columnWidth * prior.value(at: interruption))
            XCTAssertEqual(move.speed(at: interruption), columnWidth * rate, accuracy: config.velocityEpsilon)
        }
    }

    func testNavigationReversalBrakesBeforeTheOrdinarySpringTurns() {
        let config = SpringConfig.niriHorizontalViewMovement
        let frequency = sqrt(config.stiffness)
        let distance = 1.0
        let speed = frequency * distance
        let ordinary = SpringAnimation(from: distance, to: 0, initialVelocity: speed, startTime: 0, config: config)
        let reversal = SpringAnimation(
            from: distance, to: 0, initialVelocity: speed, startTime: 0, config: config, navigation: .reversal
        )
        let ordinaryTurn = speed / (frequency * (frequency * distance + speed))

        XCTAssertEqual(reversal.value(at: 0), distance)
        XCTAssertEqual(reversal.velocity(at: 0), speed)
        XCTAssertLessThan(reversal.value(at: ordinaryTurn), ordinary.value(at: ordinaryTurn))
        XCTAssertLessThan(reversal.velocity(at: ordinaryTurn), 0)
        XCTAssertEqual(reversal.duration, ordinary.duration)
        XCTAssertEqual(reversal.value(at: ordinary.duration), 0)
        XCTAssertEqual(reversal.velocity(at: ordinary.duration), 0)
    }

    func testReversalVelocityTracksTheBrakedPositionInBothDirections() {
        let config = SpringConfig.niriHorizontalViewMovement
        let period = 1 / sqrt(config.stiffness)
        let step = period * cbrt(Double.ulpOfOne)
        for direction in [-1.0, 1.0] {
            let speed = direction / period
            let spring = SpringAnimation(
                from: direction, to: 0, initialVelocity: speed, startTime: 0, config: config, navigation: .reversal
            )
            let time = period / 2
            let slope = (spring.value(at: time + step) - spring.value(at: time - step)) / (2 * step)
            XCTAssertEqual(spring.velocity(at: time), slope, accuracy: abs(speed) * sqrt(Double.ulpOfOne))
        }
    }

    func testZeroDampingSettlesImmediately() {
        let animation = SpringAnimation(
            from: 10,
            to: 100,
            startTime: 0,
            config: SpringConfig(
                dampingRatio: 0,
                stiffness: 800,
                epsilon: 0.0001,
                velocityEpsilon: 0.01
            )
        )

        XCTAssertEqual(animation.value(at: 0), 100)
        XCTAssertEqual(animation.velocity(at: 0), 0)
        XCTAssertTrue(animation.isComplete(at: 0))
    }

    func testNonpositiveCompletionThresholdsSettleImmediately() {
        let animation = SpringAnimation(
            from: 10,
            to: 100,
            startTime: 0,
            config: SpringConfig(
                dampingRatio: 1,
                stiffness: 800,
                epsilon: 0,
                velocityEpsilon: 0
            )
        )

        XCTAssertEqual(animation.value(at: 0), 100)
        XCTAssertTrue(animation.isComplete(at: 0))
    }

    func testNonfiniteInputsAndTimeFailClosed() {
        let animation = SpringAnimation(
            from: .nan,
            to: .infinity,
            initialVelocity: .nan,
            startTime: .infinity,
            config: SpringConfig(
                dampingRatio: .nan,
                stiffness: .infinity,
                epsilon: .nan,
                velocityEpsilon: .infinity
            ),
            displayRefreshRate: .nan
        )

        XCTAssertTrue(animation.value(at: 0).isFinite)
        XCTAssertEqual(animation.velocity(at: 0), 0)
        XCTAssertTrue(animation.isComplete(at: 0))
        XCTAssertTrue(animation.isComplete(at: .nan))
    }

    func testNonfiniteRebaseEndsAnimationAtFiniteTarget() {
        let animation = SpringAnimation(from: 0, to: 100, startTime: 0)
        animation.offsetBy(.infinity)

        XCTAssertTrue(animation.value(at: 0).isFinite)
        XCTAssertTrue(animation.isComplete(at: 0))
    }

    func testCubicConfigAndAnimationFailClosedOnNonFiniteInputs() {
        let config = CubicConfig(
            duration: .nan,
            controlPoint1: CGPoint(x: CGFloat.nan, y: CGFloat.infinity),
            controlPoint2: CGPoint(x: CGFloat.infinity, y: CGFloat.nan)
        )
        XCTAssertTrue(config.duration.isFinite)
        XCTAssertGreaterThanOrEqual(config.duration, 0.01)
        XCTAssertEqual(config.value(at: .nan), 1)
        XCTAssertEqual(config.value(at: .infinity), 1)
        XCTAssertTrue(config.value(at: 0.5).isFinite)

        let animation = CubicAnimation(from: 10, to: 100, startTime: 0)
        XCTAssertEqual(animation.value(at: .nan), 100)
        XCTAssertTrue(animation.isComplete(at: .nan))

        let badEndpoints = CubicAnimation(from: .nan, to: 50, startTime: .nan)
        XCTAssertEqual(badEndpoints.value(at: 0), 50)
        XCTAssertTrue(badEndpoints.isComplete(at: 0))
    }

    func testZeroDisplacementImpulseWithVelocityAnimatesAndSettlesAcrossDampingRegimes() {
        let configs = [
            SpringConfig(dampingRatio: 0.7, stiffness: 800, epsilon: 0.0001, velocityEpsilon: 0.01),
            SpringConfig(dampingRatio: 1.0, stiffness: 800, epsilon: 0.0001, velocityEpsilon: 0.01),
            SpringConfig(dampingRatio: 1.6, stiffness: 800, epsilon: 0.0001, velocityEpsilon: 0.01)
        ]

        for config in configs {
            let animation = SpringAnimation(
                from: 100,
                to: 100,
                initialVelocity: 500,
                startTime: 0,
                config: config
            )
            XCTAssertGreaterThan(animation.duration, 0, "damping=\(config.dampingRatio)")
            XCTAssertFalse(animation.isComplete(at: 0), "damping=\(config.dampingRatio)")
            XCTAssertGreaterThan(animation.value(at: 0.01), 100, "damping=\(config.dampingRatio)")
            XCTAssertEqual(animation.value(at: animation.duration), 100, "damping=\(config.dampingRatio)")
            XCTAssertTrue(animation.isComplete(at: animation.duration), "damping=\(config.dampingRatio)")
        }
    }

    func testSmallDisplacementWithHighInitialVelocityIsNotOverClamped() {
        let animation = SpringAnimation(
            from: 0,
            to: 0.001,
            initialVelocity: 100,
            startTime: 0,
            config: .default
        )
        XCTAssertGreaterThan(animation.duration, 0)
        XCTAssertGreaterThan(animation.value(at: 0.02), 0.5)
    }

    func testSmallDisplacementWithHighVelocityAnimatesAndSettlesWithResponseConfig() {
        let configs = [
            SpringConfig(response: 0.3, dampingFraction: 1.0),
            SpringConfig(response: 0.3, dampingFraction: 1.4)
        ]

        for config in configs {
            let animation = SpringAnimation(
                from: 0,
                to: 0.001,
                initialVelocity: 500,
                startTime: 0,
                config: config
            )
            XCTAssertGreaterThan(animation.duration, 0, "damping=\(config.dampingRatio)")
            XCTAssertFalse(animation.isComplete(at: 0), "damping=\(config.dampingRatio)")
            XCTAssertGreaterThan(animation.value(at: 0.01), 0.001, "damping=\(config.dampingRatio)")
            let nearEnd = max(0, animation.duration - 1e-6)
            XCTAssertLessThanOrEqual(
                abs(animation.value(at: nearEnd) - 0.001),
                config.epsilon * 1.001,
                "damping=\(config.dampingRatio)"
            )
            XCTAssertEqual(animation.value(at: animation.duration), 0.001, "damping=\(config.dampingRatio)")
            XCTAssertTrue(animation.isComplete(at: animation.duration), "damping=\(config.dampingRatio)")
        }
    }

    func testOverdampedOvershootWithNonzeroDisplacementSettlesAfterPeak() {
        let config = SpringConfig(dampingRatio: 1.5, stiffness: 400, epsilon: 0.5, velocityEpsilon: 10.0)
        let animation = SpringAnimation(
            from: 0,
            to: 10,
            initialVelocity: 530,
            startTime: 0,
            config: config
        )

        XCTAssertGreaterThan(animation.duration, 0.14)
        XCTAssertGreaterThan(animation.value(at: 0.13), 10)
        XCTAssertEqual(animation.value(at: animation.duration), 10)
        XCTAssertTrue(animation.isComplete(at: animation.duration))
    }

    func testZeroDisplacementWithNegligibleVelocitySettlesImmediately() {
        let animation = SpringAnimation(
            from: 42,
            to: 42,
            initialVelocity: 0.001,
            startTime: 0,
            config: .default
        )
        XCTAssertEqual(animation.duration, 0)
        XCTAssertTrue(animation.isComplete(at: 0))
        XCTAssertEqual(animation.value(at: 0), 42)
    }

    private func viewportSpring(
        distance: Double, velocity: Double = 0, speed: Double = 1.5
    ) -> SpringAnimation {
        SpringAnimation(
            from: 0, to: distance, initialVelocity: velocity, startTime: 0,
            config: MotionSnapshot(animationsEnabled: true, animationSpeed: speed).scaled(.niriHorizontalViewMovement)
        )
    }

    func testLongViewportScrollEndsWithinAQuarterPointOfItsTarget() {
        for (distance, settleTime, ticks) in [(500.0, 0.2357, 29.0), (1500, 0.2640, 32), (3000, 0.2818, 34)] {
            let animation = viewportSpring(distance: distance)

            XCTAssertEqual(animation.duration, settleTime, accuracy: 0.0001, "distance=\(distance)")
            XCTAssertEqual((animation.duration * 120).rounded(.up), ticks, "distance=\(distance)")
            XCTAssertEqual(
                animation.value(at: animation.duration - 1e-6), distance, accuracy: 0.2501, "distance=\(distance)"
            )
            XCTAssertEqual(animation.value(at: animation.duration), distance, "distance=\(distance)")
        }
    }

    func testInterruptedViewportScrollStopsTickingOnceMotionIsBelowAQuarterPoint() {
        assertTrimsSubpixelTail(distance: 500, velocity: 3000, settleTime: 0.2321, ticks: 28)
        assertTrimsSubpixelTail(distance: 500, velocity: -3000, settleTime: 0.2388, ticks: 29)
        assertTrimsSubpixelTail(distance: 1000, velocity: 2000, settleTime: 0.2524, ticks: 31)
        assertTrimsSubpixelTail(distance: 0, velocity: 500, settleTime: 0.1359, ticks: 17)
    }

    private func assertTrimsSubpixelTail(
        distance: Double, velocity: Double, settleTime: Double, ticks: Double, line: UInt = #line
    ) {
        let animation = viewportSpring(distance: distance, velocity: velocity)
        let stiffness = animation.config.stiffness
        let untrimmed = SpringAnimation(
            from: 0, to: distance, initialVelocity: velocity, startTime: 0,
            config: SpringConfig(dampingRatio: 1, stiffness: stiffness, epsilon: 0.0001, velocityEpsilon: 0.01)
        )

        XCTAssertEqual(animation.duration, settleTime, accuracy: 0.0001, line: line)
        XCTAssertEqual((animation.duration * 120).rounded(.up), ticks, line: line)
        XCTAssertGreaterThan(untrimmed.duration, animation.duration + 0.1, line: line)
        for time in stride(from: animation.duration, to: untrimmed.duration, by: 0.001) {
            XCTAssertEqual(untrimmed.value(at: time), distance, accuracy: 0.2501, line: line)
            XCTAssertEqual(untrimmed.velocity(at: time) / stiffness.squareRoot(), 0, accuracy: 0.2501, line: line)
        }
    }

    func testViewportSettleDistanceSurvivesSpeedAndToleranceChanges() {
        XCTAssertEqual(SpringConfig.niriHorizontalViewMovement.settleDistance, 0.25)
        XCTAssertEqual(viewportSpring(distance: 1, speed: 4).config.settleDistance, 0.25)
        XCTAssertEqual(
            SpringConfig.niriHorizontalViewMovement.with(epsilon: 0.01, velocityEpsilon: 0.1).settleDistance, 0.25
        )

        let animation = viewportSpring(distance: 1500)
        let duration = animation.duration
        animation.offsetBy(250)
        XCTAssertEqual(animation.duration, duration, accuracy: 1e-9)
    }

    func testViewportMoveBelowTheSettleDistanceEndsAtOnce() {
        let animation = viewportSpring(distance: 0.1)

        XCTAssertEqual(animation.duration, 0)
        XCTAssertEqual(animation.value(at: 0), 0.1)
    }

    func testUnitSpringsKeepTheirRelativeSettleTime() {
        let configs: [SpringConfig] = [
            .default, .snappy, .balanced, .niriWindowMovement, .niriWindowResize, WorkspaceSwipeMotion.springConfig
        ]
        for config in configs {
            XCTAssertNil(config.settleDistance)
        }
        let animation = SpringAnimation(
            from: 1, to: 0, startTime: 0,
            config: MotionSnapshot(animationsEnabled: true, animationSpeed: 1.5).scaled(.default)
        )
        XCTAssertEqual(animation.duration, 0.2171, accuracy: 0.0001)
    }
}
