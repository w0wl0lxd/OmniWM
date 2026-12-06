// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// A preset that retunes every OmniWM spring. `balanced` is today's tuning and leaves each spring unchanged.
// The animation speed multiplier applies on top of the preset.
enum AnimationFeel: String, Codable, CaseIterable, Identifiable, Sendable {
    case snappy
    case balanced
    case smooth

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .snappy: "Snappy"
        case .balanced: "Balanced"
        case .smooth: "Smooth"
        }
    }

    var stiffnessScale: Double {
        switch self {
        case .snappy: 2
        case .balanced: 1
        case .smooth: 0.5
        }
    }

    var dampingScale: Double {
        switch self {
        case .snappy: 1.1
        case .balanced: 1
        case .smooth: 1.15
        }
    }

    // Duration-based animations run faster when the springs are stiffer. A spring period scales with the
    // inverse square root of its stiffness, so the same factor keeps both kinds of motion in step.
    var timeScale: Double {
        stiffnessScale.squareRoot()
    }

    func tuned(_ config: SpringConfig) -> SpringConfig {
        guard self != .balanced else { return config }
        return SpringConfig(
            dampingRatio: config.dampingRatio * dampingScale,
            stiffness: config.stiffness * stiffnessScale,
            epsilon: config.epsilon,
            velocityEpsilon: config.velocityEpsilon
        )
    }

    func tuned(_ config: CubicConfig) -> CubicConfig {
        guard self != .balanced else { return config }
        return CubicConfig(
            duration: config.duration / timeScale,
            controlPoint1: config.controlPoint1,
            controlPoint2: config.controlPoint2
        )
    }
}
