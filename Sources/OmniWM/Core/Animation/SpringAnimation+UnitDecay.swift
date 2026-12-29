// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SpringAnimation {
    struct UnitDecay {
        let startTime: TimeInterval
        let duration: TimeInterval
        private let initialVelocity: Double
        private let config: SpringConfig
        private let settleResidual: Double

        init(startTime: TimeInterval, config: SpringConfig, initialVelocity: Double = 0) {
            let inputsAreFinite = startTime.isFinite && initialVelocity.isFinite
            let finiteInitialVelocity = inputsAreFinite ? initialVelocity : 0
            self.startTime = startTime.isFinite ? startTime : 0
            self.config = config
            self.initialVelocity = finiteInitialVelocity
            let settleTime = inputsAreFinite && config.isFiniteAndConvergent
                ? SpringAnimation.duration(
                    from: 1, target: 0, initialVelocity: finiteInitialVelocity, config: config
                )
                : 0
            duration = settleTime
            settleResidual = SpringAnimation.settleResidual(
                after: settleTime, displacement: 1, initialVelocity: finiteInitialVelocity, config: config
            )
        }

        init(_ spring: SpringAnimation) {
            startTime = spring.startTime
            duration = spring.duration
            initialVelocity = spring.initialVelocity
            config = spring.config
            settleResidual = spring.settleResidual
        }

        func carrying(speed: CGFloat, over offset: CGFloat) -> Self {
            Self(
                startTime: startTime,
                config: config.settleDistance == nil ? config : config.settlingInPoints(travel: Double(offset)),
                initialVelocity: initialVelocity + MoveAnimation.retargetedInitialVelocity(
                    physicalVelocity: Double(speed), totalFromOffset: offset
                )
            )
        }

        func isComplete(at time: TimeInterval) -> Bool {
            !time.isFinite || time >= startTime + duration
        }

        func velocity(at time: TimeInterval) -> Double {
            guard !isComplete(at: time) else { return 0 }
            let elapsed = max(0, time - startTime)
            let velocity = SpringAnimation.velocity(
                after: elapsed, displacement: 1, initialVelocity: initialVelocity, config: config
            ) - SpringAnimation.settleCorrection(settleResidual, at: elapsed, duration: duration).velocity
            return velocity.isFinite ? velocity : 0
        }

        func value(at time: TimeInterval) -> CGFloat {
            guard !isComplete(at: time) else { return 0 }
            guard time > startTime else { return 1 }
            let elapsed = time - startTime
            let value = SpringAnimation.oscillate(
                elapsed, from: 1, target: 0, initialVelocity: initialVelocity, config: config
            ) - SpringAnimation.settleCorrection(settleResidual, at: elapsed, duration: duration).offset
            return SpringAnimation.bounded(
                value, from: 1, target: 0, initialVelocity: initialVelocity, config: config
            )
        }

        func remaining(at time: TimeInterval) -> CGFloat {
            value(at: time).clamped(to: 0 ... 1)
        }
    }
}
