// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Observation

enum AnimationSpeed {
    static let range = 0.25 ... 4.0

    static func normalized(_ value: Double) -> Double {
        value.isFinite ? value.clamped(to: range) : 1
    }
}

struct MotionSnapshot: Equatable, Sendable {
    let animationsEnabled: Bool
    let animationSpeed: Double
    let animationFeel: AnimationFeel

    init(animationsEnabled: Bool, animationSpeed: Double = 1, animationFeel: AnimationFeel = .balanced) {
        self.animationsEnabled = animationsEnabled
        self.animationSpeed = AnimationSpeed.normalized(animationSpeed)
        self.animationFeel = animationFeel
    }

    static let enabled = MotionSnapshot(animationsEnabled: true)
    static let disabled = MotionSnapshot(animationsEnabled: false)

    func scaled(_ config: SpringConfig) -> SpringConfig {
        let tuned = animationFeel.tuned(config)
        guard animationSpeed != 1 else { return tuned }
        return SpringConfig(
            dampingRatio: tuned.dampingRatio,
            stiffness: tuned.stiffness * animationSpeed * animationSpeed,
            epsilon: tuned.epsilon,
            velocityEpsilon: tuned.velocityEpsilon
        )
    }

    func scaled(_ config: CubicConfig) -> CubicConfig {
        let tuned = animationFeel.tuned(config)
        guard animationSpeed != 1 else { return tuned }
        return CubicConfig(
            duration: tuned.duration / animationSpeed,
            controlPoint1: tuned.controlPoint1,
            controlPoint2: tuned.controlPoint2
        )
    }
}

@MainActor @Observable
final class MotionPolicy {
    var userAnimationsEnabled: Bool {
        didSet { if oldValue != userAnimationsEnabled { onAnimationsEnabledChange() } }
    }

    var systemReducesMotion = false {
        didSet { if oldValue != systemReducesMotion { onAnimationsEnabledChange() } }
    }

    @ObservationIgnored var onAnimationsEnabledChange: @MainActor () -> Void = {}
    var animationFeel: AnimationFeel
    var animationSpeed: Double {
        didSet {
            let normalized = AnimationSpeed.normalized(animationSpeed)
            if animationSpeed != normalized {
                animationSpeed = normalized
            }
        }
    }

    var animationsEnabled: Bool {
        get { userAnimationsEnabled && !systemReducesMotion }
        set { userAnimationsEnabled = newValue }
    }

    init(animationsEnabled: Bool = true, animationSpeed: Double = 1, animationFeel: AnimationFeel = .balanced) {
        userAnimationsEnabled = animationsEnabled
        self.animationSpeed = AnimationSpeed.normalized(animationSpeed)
        self.animationFeel = animationFeel
    }

    func snapshot() -> MotionSnapshot {
        MotionSnapshot(
            animationsEnabled: animationsEnabled,
            animationSpeed: animationSpeed,
            animationFeel: animationFeel
        )
    }
}
