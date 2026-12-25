// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct MoveAnimation {
    let animation: SpringAnimation
    let fromOffset: CGFloat

    func currentOffset(at time: TimeInterval) -> CGFloat {
        guard fromOffset.isFinite, fromOffset != 0 else { return 0 }
        return fromOffset * CGFloat(animation.value(at: time))
    }

    func currentVelocity(at time: TimeInterval) -> Double {
        guard fromOffset.isFinite, fromOffset != 0 else { return 0 }
        return Double(fromOffset) * animation.velocity(at: time)
    }

    func isComplete(at time: TimeInterval) -> Bool {
        !fromOffset.isFinite || fromOffset == 0 || animation.isComplete(at: time)
    }

    static func retargetedInitialVelocity(
        physicalVelocity: Double,
        totalFromOffset: CGFloat
    ) -> Double {
        guard physicalVelocity.isFinite,
              totalFromOffset.isFinite,
              abs(totalFromOffset) > 0.5
        else {
            return 0
        }
        let unitVelocity = physicalVelocity / Double(totalFromOffset)
        return unitVelocity.isFinite ? unitVelocity : 0
    }
}
