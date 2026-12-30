// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct SpringConfig: Equatable {
    let dampingRatio: Double
    let stiffness: Double
    let epsilon: Double
    let velocityEpsilon: Double
    let settleDistance: Double?

    init(
        dampingRatio: Double,
        stiffness: Double,
        epsilon: Double,
        velocityEpsilon: Double = 0.01,
        settleDistance: Double? = nil
    ) {
        self.dampingRatio = dampingRatio.isFinite ? max(0, dampingRatio) : dampingRatio
        self.stiffness = stiffness.isFinite ? max(0, stiffness) : stiffness
        self.epsilon = epsilon.isFinite ? max(0, epsilon) : epsilon
        self.velocityEpsilon = velocityEpsilon.isFinite ? max(0, velocityEpsilon) : velocityEpsilon
        self.settleDistance = settleDistance
    }

    init(
        response: Double,
        dampingFraction: Double,
        blendDuration: Double = 0.0,
        epsilon: Double = 0.5,
        velocityEpsilon: Double = 10.0
    ) {
        let clampedResponse = response.isFinite ? max(0.001, response) : response
        let dampingRatio = dampingFraction.isFinite ? max(0, dampingFraction) : dampingFraction
        let clampedEpsilon = epsilon.isFinite ? max(epsilon, 0.0001) : epsilon
        let beta = -log(clampedEpsilon) / clampedResponse
        let stiffness = dampingRatio.isFinite && beta.isFinite
            ? pow(beta / max(dampingRatio, Double.ulpOfOne), 2)
            : .nan
        self.init(
            dampingRatio: dampingRatio,
            stiffness: stiffness,
            epsilon: epsilon,
            velocityEpsilon: velocityEpsilon
        )
    }

    // Half a Retina pixel.
    private static let settlePoints = 0.25

    // Runs in points, unlike the presets below.
    static let niriHorizontalViewMovement = SpringConfig(
        dampingRatio: 1.0,
        stiffness: 800.0,
        epsilon: 0.0001,
        velocityEpsilon: 0.01,
        settleDistance: settlePoints
    )

    static let niriWindowMovement = SpringConfig(
        dampingRatio: 1.0,
        stiffness: 800.0,
        epsilon: 0.0001,
        velocityEpsilon: 0.01
    )

    static let niriWindowResize = SpringConfig(
        dampingRatio: 1.0,
        stiffness: 800.0,
        epsilon: 0.0001,
        velocityEpsilon: 0.01
    )

    static let snappy = SpringConfig.niriWindowMovement
    static let balanced = SpringConfig.niriWindowMovement
    static let `default` = SpringConfig.snappy

    func with(epsilon: Double, velocityEpsilon: Double) -> SpringConfig {
        SpringConfig(
            dampingRatio: dampingRatio,
            stiffness: stiffness,
            epsilon: epsilon,
            velocityEpsilon: velocityEpsilon,
            settleDistance: settleDistance
        )
    }

    // `travel` is how many points one unit of the spring's value covers.
    func settlingInPoints(travel: Double = 1) -> SpringConfig {
        SpringConfig(
            dampingRatio: dampingRatio, stiffness: stiffness, epsilon: epsilon, velocityEpsilon: velocityEpsilon,
            settleDistance: Self.settlePoints / abs(travel)
        )
    }

    var isFiniteAndConvergent: Bool {
        dampingRatio.isFinite
            && dampingRatio > 0
            && stiffness.isFinite
            && stiffness > 0
            && epsilon.isFinite
            && epsilon > 0
            && velocityEpsilon.isFinite
            && velocityEpsilon > 0
            && settleDistance.map { $0.isFinite && $0 > 0 } != false
    }
}
