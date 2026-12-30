// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

final class SpringAnimation {
    private(set) var from: Double
    private(set) var target: Double
    let initialVelocity: Double
    let startTime: TimeInterval
    let config: SpringConfig
    private(set) var latestTickTime: TimeInterval

    enum Navigation {
        case none
        case forward
        case reversal
    }

    let navigation: Navigation
    private var brakesReversal: Bool {
        navigation == .reversal
    }

    private(set) var duration: TimeInterval
    let settleResidual: Double

    init(
        from: Double,
        to: Double,
        initialVelocity: Double = 0,
        startTime: TimeInterval,
        config: SpringConfig = .default,
        displayRefreshRate: Double = 60.0,
        navigation: Navigation = .none
    ) {
        let finiteFrom = from.isFinite ? from : (to.isFinite ? to : 0)
        let finiteTarget = to.isFinite ? to : finiteFrom
        let inputsAreFinite = from.isFinite
            && to.isFinite
            && initialVelocity.isFinite
            && startTime.isFinite
            && displayRefreshRate.isFinite
            && displayRefreshRate > 0

        self.from = finiteFrom
        target = finiteTarget
        self.startTime = startTime.isFinite ? startTime : 0
        latestTickTime = self.startTime
        self.initialVelocity = initialVelocity.isFinite ? initialVelocity : 0

        self.config = config
        self.navigation = navigation
        let settleTime = inputsAreFinite && config.isFiniteAndConvergent
            ? Self.duration(
                from: finiteFrom,
                target: finiteTarget,
                initialVelocity: initialVelocity,
                config: config
            )
            : 0
        duration = settleTime
        settleResidual = Self.settleResidual(
            after: settleTime,
            displacement: finiteFrom - finiteTarget,
            initialVelocity: self.initialVelocity,
            config: config,
            brakesReversal: navigation == .reversal
        )
    }

    func value(at time: TimeInterval) -> Double {
        guard time.isFinite else { return target }
        let elapsed = max(0, time - startTime)
        if elapsed >= duration {
            return target
        }

        let value = Self.oscillate(
            elapsed,
            from: from,
            target: target,
            initialVelocity: initialVelocity,
            config: config,
            brakesReversal: brakesReversal
        ) - settleCorrection(at: elapsed).offset
        return Self.bounded(value, from: from, target: target, initialVelocity: initialVelocity, config: config)
    }

    static func bounded(
        _ value: Double,
        from: Double,
        target: Double,
        initialVelocity: Double,
        config: SpringConfig
    ) -> Double {
        guard value.isFinite else { return target }
        let (_, omega0) = params(config)
        let velocityExcursion = omega0 > Double.ulpOfOne ? abs(initialVelocity) / omega0 : 0
        let excursion = max(abs(target - from), velocityExcursion) * 10.0
        let lowerLimit = min(from, target) - excursion
        let upperLimit = max(from, target) + excursion
        return value.clamped(to: lowerLimit ... upperLimit)
    }

    func advanceTick(to time: TimeInterval) {
        guard time.isFinite else { return }
        latestTickTime = max(latestTickTime, time)
    }

    func isComplete(at time: TimeInterval) -> Bool {
        guard time.isFinite else { return true }
        return max(0, time - startTime) >= duration
    }

    func velocity(at time: TimeInterval) -> Double {
        guard time.isFinite else { return 0 }
        let elapsed = max(0, time - startTime)
        if elapsed >= duration {
            return 0
        }

        let velocity = Self.velocity(
            after: elapsed, displacement: from - target, initialVelocity: initialVelocity,
            config: config, brakesReversal: brakesReversal
        ) - settleCorrection(at: elapsed).velocity
        return velocity.isFinite ? velocity : 0
    }

    private func settleCorrection(at elapsed: TimeInterval) -> (offset: Double, velocity: Double) {
        Self.settleCorrection(settleResidual, at: elapsed, duration: duration)
    }

    static func settleResidual(
        after duration: TimeInterval,
        displacement: Double,
        initialVelocity: Double,
        config: SpringConfig,
        brakesReversal: Bool = false
    ) -> Double {
        guard config.settleDistance != nil, duration > 0 else { return 0 }
        return oscillate(
            duration, from: displacement, target: 0, initialVelocity: initialVelocity,
            config: config, brakesReversal: brakesReversal
        )
    }

    // Reaches the target without a last jump, so springs that cancel each other may end at different times.
    static func settleCorrection(
        _ residual: Double,
        at elapsed: TimeInterval,
        duration: TimeInterval
    ) -> (offset: Double, velocity: Double) {
        guard residual != 0, duration > 0 else { return (0, 0) }
        let progress = elapsed / duration
        return (residual * progress * progress, 2 * residual * progress / duration)
    }

    func offsetBy(_ delta: Double) {
        guard delta.isFinite,
              (from + delta).isFinite,
              (target + delta).isFinite
        else {
            duration = 0
            return
        }
        from += delta
        target += delta
        duration = from.isFinite && target.isFinite && config.isFiniteAndConvergent
            ? Self.duration(
                from: from,
                target: target,
                initialVelocity: initialVelocity,
                config: config
            )
            : 0
    }

    private static func params(_ config: SpringConfig) -> (beta: Double, omega0: Double) {
        let mass = 1.0
        let criticalDamping = 2.0 * sqrt(mass * config.stiffness)
        let damping = config.dampingRatio * criticalDamping
        return (
            beta: damping / (2.0 * mass),
            omega0: sqrt(config.stiffness / mass)
        )
    }

    static func oscillate(
        _ elapsed: TimeInterval,
        from: Double,
        target: Double,
        initialVelocity: Double,
        config: SpringConfig,
        brakesReversal: Bool = false
    ) -> Double {
        let (beta, omega0) = params(config)
        let x0 = from - target
        let envelope = exp(-beta * elapsed)
        let betaX0PlusV0 = beta * x0 + initialVelocity

        if abs(beta - omega0) <= Double(Float.ulpOfOne) {
            let position = target + envelope * (x0 + betaX0PlusV0 * elapsed)
            guard brakesReversal else { return position }
            let phase = beta * elapsed * envelope
            return position - 0.5 * initialVelocity * elapsed * envelope * phase * phase
        } else if beta < omega0 {
            let omega1 = sqrt(omega0 * omega0 - beta * beta)
            return target + envelope * (
                x0 * cos(omega1 * elapsed) + (betaX0PlusV0 / omega1) * sin(omega1 * elapsed)
            )
        } else {
            let omega2 = sqrt(beta * beta - omega0 * omega0)
            let slowRate = (omega0 * omega0) / (beta + omega2)
            let fastRate = beta + omega2
            let coeff = betaX0PlusV0 / omega2
            return target
                + 0.5 * (x0 + coeff) * exp(-slowRate * elapsed)
                + 0.5 * (x0 - coeff) * exp(-fastRate * elapsed)
        }
    }

    static func velocity(
        after elapsed: TimeInterval,
        displacement x0: Double,
        initialVelocity: Double,
        config: SpringConfig,
        brakesReversal: Bool = false
    ) -> Double {
        let (beta, omega0) = params(config)
        let envelope = exp(-beta * elapsed)
        let betaX0PlusV0 = beta * x0 + initialVelocity

        if abs(beta - omega0) <= Double(Float.ulpOfOne) {
            let oscillation = x0 + betaX0PlusV0 * elapsed
            let speed = envelope * (betaX0PlusV0 - beta * oscillation)
            guard brakesReversal else { return speed }
            let phase = beta * elapsed * envelope
            return speed - 1.5 * initialVelocity * envelope * (1 - beta * elapsed) * phase * phase
        } else if beta < omega0 {
            let omega1 = sqrt(omega0 * omega0 - beta * beta)
            let velocityCoefficient = betaX0PlusV0 / omega1
            let oscillation = x0 * cos(omega1 * elapsed) + velocityCoefficient * sin(omega1 * elapsed)
            let oscillationDerivative = -x0 * omega1 * sin(omega1 * elapsed) + velocityCoefficient * omega1 *
                cos(omega1 * elapsed)
            return envelope * (oscillationDerivative - beta * oscillation)
        } else {
            let omega2 = sqrt(beta * beta - omega0 * omega0)
            let slowRate = (omega0 * omega0) / (beta + omega2)
            let fastRate = beta + omega2
            let coeff = betaX0PlusV0 / omega2
            return -0.5 * slowRate * (x0 + coeff) * exp(-slowRate * elapsed)
                - 0.5 * fastRate * (x0 - coeff) * exp(-fastRate * elapsed)
        }
    }

    static func duration(
        from: Double,
        target: Double,
        initialVelocity: Double,
        config: SpringConfig
    ) -> TimeInterval {
        let (beta, omega0) = params(config)

        if !beta.isFinite || !omega0.isFinite || beta.magnitude <= Double.ulpOfOne || beta < 0 {
            return 0
        }

        let epsilon = max(config.epsilon, Double.leastNonzeroMagnitude)
        let velocityEpsilon = max(config.velocityEpsilon, Double.leastNonzeroMagnitude)
        let displacement = abs(target - from)
        let speed = abs(initialVelocity)

        if displacement <= Double.ulpOfOne, speed <= velocityEpsilon {
            return 0
        }

        if let settleDistance = config.settleDistance, abs(beta - omega0) <= Double(Float.ulpOfOne) {
            return criticalSettleTime(
                offset: from - target, velocity: initialVelocity, beta: beta, distance: settleDistance
            )
        }

        var estimate = -log(epsilon) / beta
        if speed > velocityEpsilon {
            estimate = max(
                estimate,
                velocityDurationFloor(
                    speed: speed,
                    beta: beta,
                    omega0: omega0,
                    epsilon: epsilon,
                    velocityEpsilon: velocityEpsilon
                )
            )
        }
        guard estimate.isFinite, estimate >= 0 else { return 0 }

        if abs(beta - omega0) <= Double(Float.ulpOfOne) || beta < omega0 {
            return estimate
        }

        var overdampedEstimate = estimate
        if speed > velocityEpsilon {
            overdampedEstimate = max(
                overdampedEstimate,
                overdampedVelocityFloor(
                    offset: from - target,
                    initialVelocity: initialVelocity,
                    beta: beta,
                    omega0: omega0,
                    epsilon: epsilon
                )
            )
        }

        return overdampedDuration(
            from: from, target: target, initialVelocity: initialVelocity, config: config, estimate: overdampedEstimate
        )
    }
}

extension SpringAnimation {
    private static func criticalSettleTime(
        offset x0: Double,
        velocity: Double,
        beta: Double,
        distance: Double
    ) -> TimeInterval {
        // With s = beta * t, offset and velocity / beta both stay within (amplitude + slope * s) * e^(-s).
        let velocityOffset = velocity / beta
        let amplitude = max(abs(x0), abs(velocityOffset))
        let slope = abs(x0 + velocityOffset)
        let logRatio = log((amplitude + slope) / distance)
        guard logRatio.isFinite, logRatio > 0 else { return 0 }
        // The start lies past the last crossing and every step approaches it from above, so stopping early is safe.
        var scaled = max(1, 2 * logRatio)
        for _ in 0 ..< 8 {
            scaled = max(0, log((amplitude + slope * scaled) / distance))
        }
        return scaled / beta
    }

    private static func criticalDecayTime(factor: Double, beta: Double) -> TimeInterval {
        guard factor > 1.0 else { return 0 }
        let base = log(factor)
        var scaled = log(factor * max(1.0, base))
        for _ in 0 ..< 2 {
            guard scaled > 1.0, scaled.isFinite else { break }
            let residual = scaled - log(factor * scaled)
            let derivative = 1.0 - 1.0 / scaled
            scaled -= residual / derivative
        }
        return scaled.isFinite ? max(0, scaled / beta) : 0
    }

    private static func velocityDurationFloor(
        speed: Double,
        beta: Double,
        omega0: Double,
        epsilon: Double,
        velocityEpsilon: Double
    ) -> TimeInterval {
        let velocityExcursion = omega0 > Double.ulpOfOne ? speed / omega0 : 0
        let positionFactor = max(1.0, velocityExcursion / epsilon)
        let velocityFactor = max(1.0, speed / velocityEpsilon)
        var estimate = max(log(positionFactor), log(velocityFactor)) / beta
        guard estimate.isFinite else { return 0 }
        if abs(beta - omega0) <= Double(Float.ulpOfOne) {
            // Critically damped response carries a linear `t` factor (`beta * t * e^(-beta * t)`).
            estimate = max(
                estimate,
                criticalDecayTime(factor: positionFactor, beta: beta),
                criticalDecayTime(factor: velocityFactor, beta: beta)
            )
        }
        return estimate.isFinite ? estimate : 0
    }

    private static func overdampedVelocityFloor(
        offset x0: Double,
        initialVelocity: Double,
        beta: Double,
        omega0: Double,
        epsilon: Double
    ) -> TimeInterval {
        let omega2 = sqrt(beta * beta - omega0 * omega0)
        guard omega2 > Double.ulpOfOne else { return 0 }
        var floor: TimeInterval = 0

        let peakDenominator = beta * initialVelocity + omega0 * omega0 * x0
        if abs(peakDenominator) > Double.ulpOfOne {
            let rawRatio = (omega2 * initialVelocity) / peakDenominator
            if rawRatio > 0, rawRatio < 1 {
                let peakTime = atanh(min(rawRatio, 1.0 - Double.ulpOfOne)) / omega2
                if peakTime.isFinite {
                    floor = max(floor, peakTime + 0.001)
                }
            }
        }

        let slowRate = max(beta - omega2, Double.leastNonzeroMagnitude)
        let tailAmplitude = max(abs(initialVelocity), abs((beta + omega2) * x0 + initialVelocity))
        let tailFactor = max(1.0, tailAmplitude / (2.0 * omega2 * epsilon))
        let tailEstimate = log(tailFactor) / slowRate
        if tailEstimate.isFinite {
            floor = max(floor, tailEstimate)
        }
        return floor
    }

    private static func overdampedDuration(
        from: Double,
        target: Double,
        initialVelocity: Double,
        config: SpringConfig,
        estimate: TimeInterval
    ) -> TimeInterval {
        let delta: Double = 0.001
        var x0 = estimate
        var y0 = oscillate(x0, from: from, target: target, initialVelocity: initialVelocity, config: config)

        for _ in 0 ... 1001 {
            let slope = (
                oscillate(x0 + delta, from: from, target: target, initialVelocity: initialVelocity, config: config) - y0
            ) / delta
            guard slope.isFinite, abs(slope) > Double.ulpOfOne else {
                return fallbackOverdampedDuration(x0: x0, estimate: estimate)
            }

            let x1 = (target - y0 + slope * x0) / slope
            guard x1.isFinite else {
                return fallbackOverdampedDuration(x0: x0, estimate: estimate)
            }
            let y1 = oscillate(x1, from: from, target: target, initialVelocity: initialVelocity, config: config)
            guard y1.isFinite else {
                return fallbackOverdampedDuration(x0: x0, estimate: estimate)
            }

            if abs(target - y1) <= config.epsilon {
                return max(0, x1)
            }
            x0 = x1
            y0 = y1
        }

        return fallbackOverdampedDuration(x0: x0, estimate: estimate)
    }

    private static func fallbackOverdampedDuration(x0: Double, estimate: TimeInterval) -> TimeInterval {
        if x0.isFinite, x0 > 0 {
            return x0
        }
        return estimate.isFinite ? max(0, estimate) : 0
    }
}
