// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

final class SpringAnimationTests: XCTestCase {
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
}
